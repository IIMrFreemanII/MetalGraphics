import simd

/// One answer a `ChoiceCard` offers: a label, and an optional line under it.
public struct ChoiceOption: Sendable, Equatable {
  public var label: String
  public var description: String?

  public init(_ label: String, description: String? = nil) {
    self.label = label
    self.description = description
  }
}

/// What the user answered a `ChoiceCard`: the labels picked, in the options' order, and the text
/// typed in its Other field (nil when none was typed).
public struct ChoiceAnswer: Sendable, Equatable {
  public var choices: [String]
  public var text: String?

  public init(choices: [String] = [], text: String? = nil) {
    self.choices = choices
    self.text = text
  }
}

/// How a `ChoiceCard` was settled.
public enum ChoiceResolution: Sendable, Equatable {
  case answered(ChoiceAnswer)
  /// The question was withdrawn (the turn stopped) before the user answered.
  case cancelled
}

/// A `ChoiceCard`'s sizes, type and colours.
public enum ChoiceCardMetrics {
  public static let padding: Float = 10
  public static let spacing: Float = 8
  public static let optionSpacing: Float = 2
  public static let borderWidth: Float = 1
  /// A row with only a label; with a description under it, `tallRowHeight`.
  public static let rowHeight: Float = 26
  public static let tallRowHeight: Float = 38
  public static var radius: Float { Theme.current.radii.md }
  public static var titleFont: TextFont { Theme.current.typography.headline }
  public static var hintFont: TextFont { Theme.current.typography.subheadline }
  public static var detailFont: TextFont { Theme.current.typography.callout }
  public static let fill: float4 = .card
  public static let borderColor: float4 = .accent
  public static let hintColor: float4 = .tertiaryLabel
  public static let resolvedColor: float4 = .secondaryLabel
  public static let otherPrompt = "Other\u{2026}"

  /// The line under the question.
  public static func hint(multiSelect: Bool) -> String { multiSelect ? "Choose any" : "Choose one" }

  /// What a resolved card says.
  public static func resolvedText(_ resolution: ChoiceResolution) -> String {
    switch resolution {
    case .cancelled: return "Cancelled"
    case .answered(let answer):
      let parts = answer.choices + (answer.text.map { ["\u{201C}\($0)\u{201D}"] } ?? [])
      return "Answered: " + (parts.isEmpty ? "nothing" : parts.joined(separator: ", "))
    }
  }
}

/// A question from an agent with the answers it offers: a card with an accent border, the
/// question, "Choose one" or "Choose any", the options as rows (a label and a line under it),
/// an optional Other field for an answer of the user's own, and Submit, which waits for a choice
/// or text. Once answered, the rows give way to the answer. Not in SwiftUI.
///
///     ChoiceCard(question: "Which style should the button use?",
///                options: [ChoiceOption("Bordered"), ChoiceOption("Prominent", description: "Filled with the accent")],
///                allowOther: true) { answer in
///       agent.answer(answer)
///     }
public final class ChoiceCard : SingleChildElement {
  public private(set) var question: String
  public private(set) var options: [ChoiceOption]
  public let allowOther: Bool
  public let multiSelect: Bool
  public private(set) var resolution: ChoiceResolution?
  /// The labels picked so far, in the options' order.
  public var selection: [String] { options.indices.filter { picked.contains($0) }.map { options[$0].label } }
  public private(set) var otherText = ""
  /// What Submit reports.
  public var onSubmit: ((ChoiceAnswer) -> Void)?

  private var picked: Set<Int> = []
  private var rows: [ListRow] = []
  private let rowsStack = VStack(alignment: .leading, spacing: ChoiceCardMetrics.optionSpacing)
  /// The rows in the list rows' own type: a row with no subtitle takes its font from around it.
  private let rowsBlock: UIElement
  private let questionText: Text
  private let hintText: Text
  private let resolvedText = Text("").font(ChoiceCardMetrics.detailFont).foregroundColor(ChoiceCardMetrics.resolvedColor).lineLimit(nil)
  private let field: TextField
  private let submitButton: Button
  private let column = VStack(alignment: .leading, spacing: ChoiceCardMetrics.spacing)
  private weak var context: UIContext?

  public init(
    question: String, options: [ChoiceOption], allowOther: Bool = false, multiSelect: Bool = false,
    onSubmit: ((ChoiceAnswer) -> Void)? = nil
  ) {
    self.question = question
    self.options = options
    self.allowOther = allowOther
    self.multiSelect = multiSelect
    self.onSubmit = onSubmit
    // As many lines as the question needs, whatever limit the card sits under.
    self.questionText = Text(question).font(ChoiceCardMetrics.titleFont).lineLimit(nil)
    self.hintText = Text(ChoiceCardMetrics.hint(multiSelect: multiSelect)).font(ChoiceCardMetrics.hintFont)
      .foregroundColor(ChoiceCardMetrics.hintColor)
    self.field = TextField("", text: "", prompt: ChoiceCardMetrics.otherPrompt).accessibilityLabel("Other answer")
    self.submitButton = Button("Submit").buttonStyle(.borderedProminent).disabled(true)
    self.rowsBlock = self.rowsStack.font(ListRowMetrics.titleFont)
    super.init()
    self.field.onTextChange = { [unowned self] text in self.edited(text) }
    self.submitButton.action = { [unowned self] in self.submit() }
    self.rows = self.makeRows()
    self.rowsStack.applyContent(self.rows)
    self.column.applyContent(self.pendingContent)
    let shape = UIShape.rect(cornerRadius: ChoiceCardMetrics.radius)
    self.applyContent([
      self.column
        .frame(maxWidth: .infinity, alignment: .leading)
        .padding(ChoiceCardMetrics.padding)
        .background(ChoiceCardMetrics.fill, in: shape)
        .border(ChoiceCardMetrics.borderColor, width: ChoiceCardMetrics.borderWidth, in: shape)
    ])
  }

  public override func mount(_ context: UIContext) {
    self.context = context
  }

  public override func unmount(_ context: UIContext) {
    self.context = nil
  }

  public func setQuestion(_ question: String, _ context: UIContext) {
    guard question != self.question else { return }
    self.question = question
    self.questionText.setText(question, context)
  }

  /// New options clear the selection.
  public func setOptions(_ options: [ChoiceOption], _ context: UIContext) {
    guard options != self.options else { return }
    self.options = options
    self.picked = []
    self.rows = self.makeRows()
    self.rowsStack.replaceChildren(self.rows, context)
    self.updateSubmit(context)
  }

  /// Picks or unpicks an option by label, as a click on its row does.
  public func toggle(_ label: String, _ context: UIContext) {
    guard let index = options.firstIndex(where: { $0.label == label }) else { return }
    self.toggle(index, context)
  }

  /// Shows the answer in place of the options; nil brings them back.
  public func setResolved(_ resolution: ChoiceResolution?, _ context: UIContext) {
    guard resolution != self.resolution else { return }
    let had = self.resolution != nil
    self.resolution = resolution
    if let resolution { self.resolvedText.setText(ChoiceCardMetrics.resolvedText(resolution), context) }
    guard had != (resolution != nil) else { return }
    self.column.replaceChildren(resolution == nil ? self.pendingContent : [self.questionText, self.resolvedText], context)
  }

  // MARK: - Content

  private var pendingContent: [UIElement] {
    var content: [UIElement] = [self.questionText, self.hintText, self.rowsBlock]
    if self.allowOther { content.append(self.field) }
    content.append(HStack(spacing: 6) { Spacer(); self.submitButton })
    return content
  }

  private func makeRows() -> [ListRow] {
    let tall = options.contains { $0.description?.isEmpty == false }
    return options.indices.map { index in
      let option = options[index]
      let row = ListRow(option.label, subtitle: option.description, selected: false,
                        height: tall ? ChoiceCardMetrics.tallRowHeight : ChoiceCardMetrics.rowHeight, margin: 0)
      row.action = { [unowned self] in
        guard let context = self.context else { return }
        self.toggle(index, context)
      }
      return row
    }
  }

  private func toggle(_ index: Int, _ context: UIContext) {
    guard resolution == nil, rows.indices.contains(index) else { return }
    if multiSelect {
      if picked.contains(index) { picked.remove(index) } else { picked.insert(index) }
    } else {
      picked = picked == [index] ? [] : [index]
    }
    for (i, row) in rows.enumerated() { row.setSelected(picked.contains(i), context) }
    self.updateSubmit(context)
  }

  private func edited(_ text: String) {
    self.otherText = text
    guard let context else { return }
    // A typed answer replaces a single choice.
    if !multiSelect, !trimmedOther.isEmpty, !picked.isEmpty {
      picked = []
      for row in rows { row.setSelected(false, context) }
    }
    self.updateSubmit(context)
  }

  private var trimmedOther: String { otherText.trimmingCharacters(in: .whitespacesAndNewlines) }

  private var answer: ChoiceAnswer {
    ChoiceAnswer(choices: selection, text: allowOther && !trimmedOther.isEmpty ? trimmedOther : nil)
  }

  private func updateSubmit(_ context: UIContext) {
    let answer = self.answer
    self.submitButton.setDisabled(answer.choices.isEmpty && answer.text == nil, context)
  }

  private func submit() {
    let answer = self.answer
    guard resolution == nil, !answer.choices.isEmpty || answer.text != nil else { return }
    onSubmit?(answer)
  }
}
