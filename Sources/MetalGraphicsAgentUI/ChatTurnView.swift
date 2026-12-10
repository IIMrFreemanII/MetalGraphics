import AppKit
import Foundation
import MetalGraphicsAgent
import MetalGraphicsAutomation
import MetalGraphicsLib

/// What a turn view asks its panel to do. The panel runs them on the main actor.
public struct ChatTurnActions {
  public var openReference: (AgentReference, AgentTurn) -> Void
  public var hoverReference: (AgentReference?) -> Void
  public var decide: (UUID, AgentApprovalDecision) -> Void
  public var undo: (AgentTurn) -> Void
  public var rewind: (AgentTurn) -> Void
  public var runPlan: (AgentTurn, UUID) -> Void
  public var revert: (AgentTurn, UUID) -> Void
  /// Accepts (true) or rejects a proposed change.
  public var resolveChange: (UUID, Bool) -> Void
  /// How a reference looks now, for chips and links.
  public var display: (AgentReference, String?) -> AgentChipDisplay
  /// A file beside the chat (renders, images).
  public var fileURL: (String) -> URL
  public var canUndo: (AgentTurn) -> Bool
  /// The app's agent actions for an item (a failed check's "Fix with Claude"), and running one.
  public var itemActions: (AgentReference) -> [String] = { _ in [] }
  public var runItemAction: (String, AgentReference) -> Void = { _, _ in }
  /// The user answered a choice card (`ask_user`): the labels picked and the text typed.
  public var answer: (UUID, ChoiceAnswer) -> Void = { _, _ in }
  /// Runs the checks a turn's summary lists as not run, and whether that can start now.
  public var verify: (AgentTurn) -> Void = { _ in }
  public var canVerify: (AgentTurn) -> Bool = { _ in false }
  /// Folds or unfolds a turn (its steps), and whether the chat shows it folded now.
  public var setFolded: (AgentTurn, Bool) -> Void = { _, _ in }
  public var isFolded: (AgentTurn) -> Bool = { _ in false }
  /// Rewinds to before the turn and puts its message back in the composer; a new chat with the turns up to it.
  public var edit: (AgentTurn) -> Void = { _ in }
  public var branch: (AgentTurn) -> Void = { _ in }
  /// Saves the turn's message as a prompt to use again with `/`.
  public var savePrompt: (AgentTurn) -> Void = { _ in }

  public init(
    openReference: @escaping (AgentReference, AgentTurn) -> Void, hoverReference: @escaping (AgentReference?) -> Void,
    decide: @escaping (UUID, AgentApprovalDecision) -> Void, undo: @escaping (AgentTurn) -> Void,
    rewind: @escaping (AgentTurn) -> Void, runPlan: @escaping (AgentTurn, UUID) -> Void,
    revert: @escaping (AgentTurn, UUID) -> Void, resolveChange: @escaping (UUID, Bool) -> Void,
    display: @escaping (AgentReference, String?) -> AgentChipDisplay, fileURL: @escaping (String) -> URL,
    canUndo: @escaping (AgentTurn) -> Bool
  ) {
    self.openReference = openReference
    self.hoverReference = hoverReference
    self.decide = decide
    self.undo = undo
    self.rewind = rewind
    self.runPlan = runPlan
    self.revert = revert
    self.resolveChange = resolveChange
    self.display = display
    self.fileURL = fileURL
    self.canUndo = canUndo
  }
}

/// One turn of the transcript: the user's message, the plan, then the agent's blocks in the
/// order they streamed. Each block keeps its view while the turn updates, so streaming text,
/// a tool card's status or an approval changes only that view.
public final class ChatTurnView: SingleChildElement {
  public private(set) var turn: AgentTurn
  private let actions: ChatTurnActions
  private let userMessage: ChatMessage
  private let userText: MarkdownText
  private let images = HStack(spacing: Theme.current.spacing.xs)
  private let planSlot = SingleChildElement()
  private let plan = PlanChecklist(items: [])
  private let reply: ChatMessage
  private let summarySlot = SingleChildElement()
  private let blocksStack = VStack(alignment: .leading, spacing: Theme.current.spacing.sm)
  private let footerStatus = Text("").font(.caption).foregroundColor(.secondaryLabel)
  private var undoButton: Button!
  private var moreButton: UIElement!
  private var blockViews: [UUID: BlockView] = [:]
  private var blockOrder: [UUID] = []
  /// What the reply holds now, to rebuild it only when this changes.
  private var shownPieces: [Piece] = []
  private var isFoldedNow = false
  /// Runs of tool calls the user opened, by the run's first block. Not saved.
  private var expandedRuns: Set<UUID> = []
  private weak var context: UIContext?
  private var displayedImages: [String] = []

  public init(_ turn: AgentTurn, actions: ChatTurnActions) {
    self.turn = turn
    self.actions = actions
    userText = MarkdownText(turn.message.text)
    userMessage = ChatMessage(role: .user, title: "You · Turn \(turn.number)", detail: nil)
    reply = ChatMessage(role: .assistant, title: "Claude", detail: nil)
    super.init()
    let spacing = Theme.current.spacing
    Self.configureLinks(userText, turn: { [weak self] in self?.turn }, actions: actions)
    undoButton = Button("Undo Turn") { [weak self] in
      guard let self else { return }
      actions.undo(self.turn)
    }.buttonStyle(.borderless)
    // Rewind, Edit and Branch share a "⋯" menu, made afresh each time it opens so it reads the turn as it is
    // then: four text buttons beside the status line do not fit a 380 pt panel.
    let more = Button(label: { Image(icon: .ellipsis).frame(width: 24, height: 24) }).buttonStyle(.borderless)
    let moreMenu = more.contextMenu { [weak self] in
      guard let self else { return [] }
      let turn = self.turn
      let running = turn.status == .running
      return [
        MenuItem("Rewind to Here", disabled: running || turn.rewound || turn.checkpoint == nil) { [weak self] in self?.actions.rewind(turn) } as UIElement,
        MenuItem("Edit", disabled: running || turn.rewound) { [weak self] in self?.actions.edit(turn) } as UIElement,
        MenuItem("Branch", disabled: running) { [weak self] in self?.actions.branch(turn) } as UIElement,
        MenuItem("Save as Prompt", disabled: turn.message.text.trimmingCharacters(in: .whitespacesAndNewlines).isEmpty) { [weak self] in self?.actions.savePrompt(turn) } as UIElement,
      ]
    }
    more.action = { [unowned moreMenu] in moreMenu.open() }
    moreButton = moreMenu.help("More: Rewind to Here restores the app to before this turn · Edit puts this message back in the composer to change and send again · Branch starts a new chat with the turns up to this one")
    let header = DraggableElement(AgentReference.turn(turn.number)) { [userMessage] in userMessage }
    child = VStack(alignment: .leading, spacing: spacing.sm) {
      header
      planSlot
      reply
      // The slot and the footer share a zero-spacing stack, so an empty slot adds no gap.
      VStack(alignment: .leading, spacing: 0) {
        summarySlot
        HStack(spacing: spacing.sm) {
          footerStatus
          Spacer()
          undoButton.help("Revert every change this turn made, as one step")
          moreButton
        }.padding(Inset(horizontal: 10))
      }
    }.padding(.bottom, spacing.md)
  }

  public override func mount(_ context: UIContext) {
    super.mount(context)
    self.context = context
  }

  public override func unmount(_ context: UIContext) {
    self.context = nil
    super.unmount(context)
  }

  public override func onMount(_ context: UIContext) {
    super.onMount(context)
    apply(turn, force: true, context)
  }

  static func configureLinks(_ text: MarkdownText, turn: @escaping () -> AgentTurn?, actions: ChatTurnActions) {
    text.linkStyle = { url in
      guard let reference = AgentReference.parse(url) else { return nil }
      let display = actions.display(reference, nil)
      switch display.state {
      case .normal: return MarkdownLinkStyle(hue: display.hue)
      case .renamed(let previous): return MarkdownLinkStyle(hue: display.hue, help: "Now “\(display.label)”, was “\(previous)”")
      case .deleted(let note, _): return MarkdownLinkStyle(hue: display.hue, isStruck: true, help: note)
      }
    }
    text.onLinkTap = { url in
      guard let reference = AgentReference.parse(url), let turn = turn() else {
        if url.scheme == "https" || url.scheme == "http" {
          // An outside link opens only after the user confirms it.
          DispatchQueue.main.async {
            let alert = NSAlert()
            alert.messageText = "Open this link?"
            alert.informativeText = url.absoluteString
            alert.addButton(withTitle: "Open")
            alert.addButton(withTitle: "Cancel")
            if alert.runModal() == .alertFirstButtonReturn { NSWorkspace.shared.open(url) }
          }
        }
        return
      }
      actions.openReference(reference, turn)
    }
    text.onLinkHover = { url in actions.hoverReference(url.flatMap(AgentReference.parse)) }
  }

  public func update(_ turn: AgentTurn, _ context: UIContext) {
    guard turn != self.turn else {
      // Nothing of the turn changed, but the chat's default may have: a newer turn finished.
      refreshFold(context)
      return
    }
    apply(turn, force: false, context)
  }

  /// Whether the turn shows folded: its own choice, else the chat's default (the panel's).
  private func resolveFolded(_ turn: AgentTurn) -> Bool {
    if let folded = turn.folded { return folded }
    if turn.status == .running { return false }
    return actions.isFolded(turn)
  }

  private func refreshFold(_ context: UIContext) {
    let folded = resolveFolded(turn)
    guard folded != isFoldedNow else { return }
    isFoldedNow = folded
    applyPlan(turn, context)
    rebuildContent(turn, context)
  }

  /// The plan checklist: a folded turn shows it only while a step is unfinished.
  private func applyPlan(_ turn: AgentTurn, _ context: UIContext) {
    plan.setItems(turn.plan.map { PlanItem($0.text, status: Self.planStatus($0.status)) }, context)
    let visible = !turn.plan.isEmpty && (!isFoldedNow || turn.plan.contains { $0.status != .completed })
    planSlot.setChild(visible ? plan : EmptyElement(), context)
  }

  /// Chips may show a different name or state after scene edits.
  public func refreshReferences(_ context: UIContext) {
    userText.refreshLinks(context)
    for view in blockViews.values { view.refreshReferences(context) }
  }

  private func apply(_ turn: AgentTurn, force: Bool, _ context: UIContext) {
    let old = self.turn
    self.turn = turn
    let folded = resolveFolded(turn)
    let foldChanged = folded != isFoldedNow
    isFoldedNow = folded
    if force || old.message != turn.message {
      userText.setMarkdown(turn.message.text, context)
      updateImages(turn, context)
      userMessage.setContent(turn.message.images.isEmpty ? [userText] : [userText, images], context)
    }
    if force || old.mode != turn.mode || old.status != turn.status || old.model != turn.model {
      userMessage.setDetail(turn.mode == .auto ? nil : turn.mode.title + " mode", context)
      reply.setTitle("Claude" + (turn.model.map { " · " + $0.capitalized } ?? ""), context)
    }
    if force || old.plan != turn.plan || foldChanged {
      applyPlan(turn, context)
    }
    if force || old.rewound != turn.rewound {
      userMessage.setDimmed(turn.rewound, context)
      reply.setDimmed(turn.rewound, context)
    }
    updateBlocks(turn, force: force, context)
    if force || old.summary != turn.summary || old.status != turn.status {
      if turn.status != .running, let summary = turn.summary {
        summarySlot.setChild(TurnSummaryView.make(summary, turn: turn, actions: actions, canVerify: actions.canVerify(turn))
          .padding(Inset(left: 10, right: 10, bottom: Theme.current.spacing.sm)), context)
      } else {
        summarySlot.setChild(EmptyElement(), context)
      }
    }
    updateFooter(turn, context)
  }

  public func updateFooter(_ turn: AgentTurn, _ context: UIContext) {
    footerStatus.setText(Self.statusLine(turn), context)
    undoButton.setDisabled(!actions.canUndo(turn), context)
  }

  /// A token count in a footer or a tooltip: "950", "12.4k", "1.2M".
  public static func tokens(_ n: Int) -> String {
    if n < 1_000 { return "\(n)" }
    if n < 1_000_000 { return String(format: "%.1fk", Double(n) / 1_000) }
    return String(format: "%.1fM", Double(n) / 1_000_000)
  }

  public static func statusLine(_ turn: AgentTurn) -> String {
    let tools = turn.toolCount
    let seconds = (turn.finished ?? Date()).timeIntervalSince(turn.started)
    var parts: [String] = []
    switch turn.status {
    case .running: parts.append("Running")
    case .completed: parts.append("Done")
    case .stopped: parts.append("Stopped")
    case .failed: parts.append("Failed")
    }
    if tools > 0 { parts.append("\(tools) tool\(tools == 1 ? "" : "s")") }
    if let usage = turn.usage, usage.prompt + usage.output > 0 {
      // Cached input costs a tenth of new input: without its share the count overstates the bill.
      let cached = usage.cachedPercent.map { " (\($0)% cached)" } ?? ""
      parts.append("\(tokens(usage.prompt)) in\(cached) · \(tokens(usage.output)) out")
    }
    if turn.status != .running { parts.append(seconds < 10 ? String(format: "%.1f s", seconds) : "\(Int(seconds)) s") }
    if let cost = turn.costUSD, cost > 0 { parts.append(String(format: "$%.3f", cost)) }
    if turn.undone { parts.append("undone") }
    if turn.rewound { parts.append("rewound") }
    return parts.joined(separator: " · ")
  }

  private static func planStatus(_ status: AgentPlanStep.Status) -> PlanItemStatus {
    switch status {
    case .pending: .pending
    case .inProgress: .inProgress
    case .completed: .completed
    }
  }

  private func updateImages(_ turn: AgentTurn, _ context: UIContext) {
    guard displayedImages != turn.message.images else { return }
    displayedImages = turn.message.images
    images.replaceChildren(turn.message.images.compactMap { name in
      guard let image = NSImage(contentsOf: actions.fileURL(name)) else { return nil }
      return Image(nsImage: image).resizable().scaledToFit().frame(maxWidth: 96, maxHeight: 64)
        .draggable(AgentReference.image(name))
    }, context)
  }

  private func updateBlocks(_ turn: AgentTurn, force: Bool, _ context: UIContext) {
    let ids = turn.blocks.map(\.id)
    for entry in turn.blocks {
      if let view = blockViews[entry.id] {
        // A view outside the tree (folded away) takes the block without touching its elements:
        // it applies everything when it is mounted.
        if view.mounted { view.update(entry.block, turn: turn, context) } else { view.stage(entry.block, turn: turn) }
      } else {
        let view = BlockView(entry, turn: turn, actions: actions)
        blockViews[entry.id] = view
      }
    }
    if force || ids != blockOrder {
      let present = Set(ids)
      blockViews = blockViews.filter { present.contains($0.key) }
      expandedRuns.formIntersection(present)
      blockOrder = ids
    }
    rebuildContent(turn, context, force: force)
  }

  /// One entry of the reply, in order. Views are kept; only this list is compared and, when it
  /// changed, the reply's children are replaced.
  private enum Piece: Equatable {
    case block(UUID)
    case placeholder(String)
    case showSteps(Int)
    case hideSteps
    case run(UUID, count: Int, label: String)
    case hideRun(UUID)
  }

  /// A run of this many succeeded tool calls in a row shows as one line.
  static let minimumRun = 3

  private func pieces(_ turn: AgentTurn) -> [Piece] {
    let blocks = turn.blocks
    guard !blocks.isEmpty else {
      return isFoldedNow ? [] : [.placeholder(turn.status == .running ? "Working…" : "No reply.")]
    }
    if isFoldedNow {
      var result: [Piece] = []
      var hidden = blocks.count
      if let last = blocks.last(where: { if case .text = $0.block { true } else { false } }) {
        result.append(.block(last.id))
        hidden -= 1
      }
      if hidden > 0 { result.append(.showSteps(hidden)) }
      return result
    }
    var result: [Piece] = []
    var i = 0
    while i < blocks.count {
      var end = i
      while end < blocks.count, Self.isSucceededTool(blocks[end].block) { end += 1 }
      if end - i >= Self.minimumRun {
        let first = blocks[i].id
        if expandedRuns.contains(first) {
          result.append(.hideRun(first))
          result.append(contentsOf: blocks[i..<end].map { .block($0.id) })
        } else {
          result.append(.run(first, count: end - i, label: Self.runLabel(blocks[i..<end])))
        }
        i = end
      } else {
        result.append(.block(blocks[i].id))
        i += 1
      }
    }
    if turn.status.isTerminal, blocks.count >= 2 { result.append(.hideSteps) }
    return result
  }

  private static func isSucceededTool(_ block: AgentBlock) -> Bool {
    if case .tool(let tool) = block, tool.status == .succeeded { true } else { false }
  }

  /// "4 tool calls: scene_inspect ×3, graph_query", cut to 60 characters of names.
  private static func runLabel(_ run: ArraySlice<AgentBlockEntry>) -> String {
    var order: [String] = []
    var counts: [String: Int] = [:]
    for entry in run {
      guard case .tool(let tool) = entry.block else { continue }
      if counts[tool.name] == nil { order.append(tool.name) }
      counts[tool.name, default: 0] += 1
    }
    var names = order.map { counts[$0]! > 1 ? "\($0) ×\(counts[$0]!)" : $0 }.joined(separator: ", ")
    if names.count > 60 { names = String(names.prefix(59)) + "…" }
    return "\(run.count) tool calls: \(names)"
  }

  private func rebuildContent(_ turn: AgentTurn, _ context: UIContext, force: Bool = false) {
    let pieces = pieces(turn)
    guard force || pieces != shownPieces else { return }
    shownPieces = pieces
    let elements: [UIElement] = pieces.compactMap { piece -> UIElement? in
      switch piece {
      case .block(let id): return blockViews[id]
      case .placeholder(let text): return Text(text).font(.callout).foregroundColor(.secondaryLabel)
      case .showSteps(let count):
        return Button(count == 1 ? "Show 1 step" : "Show \(count) steps") { [weak self] in
          guard let self else { return }
          actions.setFolded(self.turn, false)
        }.buttonStyle(.borderless).help("Show everything this turn did")
      case .hideSteps:
        return Button("Hide steps") { [weak self] in
          guard let self else { return }
          actions.setFolded(self.turn, true)
        }.buttonStyle(.borderless).help("Show only the reply")
      case .run(let first, _, let label):
        return Button(label) { [weak self] in self?.setRun(first, expanded: true) }.buttonStyle(.borderless)
          .help("Show these tool calls")
      case .hideRun(let first):
        return Button("Hide tool calls") { [weak self] in self?.setRun(first, expanded: false) }.buttonStyle(.borderless)
          .help("Collapse these tool calls")
      }
    }
    reply.setContent(elements, context)
  }

  private func setRun(_ first: UUID, expanded: Bool) {
    guard let context else { return }
    if expanded { expandedRuns.insert(first) } else { expandedRuns.remove(first) }
    rebuildContent(turn, context)
  }

  /// A chip for a reference: its look now, opening it on tap, highlighting it on hover.
  static func chip(_ reference: AgentReference, turn: AgentTurn, actions: ChatTurnActions) -> ReferenceChip {
    let display = actions.display(reference, nil)
    let chip = ReferenceChip(letter: display.letter, hue: display.hue, label: display.label, state: BlockView.chipState(display.state))
    chip.onTap = { actions.openReference(reference, turn) }
    chip.onHoverChange = { hovering in actions.hoverReference(hovering ? reference : nil) }
    return chip
  }

  /// The view of one tool card, to expand it when its chip is clicked.
  public func toolCard(_ callID: String) -> ToolCallCard? {
    for (id, view) in blockViews where turn.blocks.first(where: { $0.id == id }).map({ if case .tool(let t) = $0.block { t.callID == callID } else { false } }) == true {
      return view.toolCard
    }
    return nil
  }
}

/// The view of one block, kept while the block changes.
private final class BlockView: SingleChildElement {
  private let entryID: UUID
  private var block: AgentBlock
  private var turn: AgentTurn
  private let actions: ChatTurnActions
  private var markdown: MarkdownText?
  private var thinking: ThinkingBlock?
  private(set) var toolCard: ToolCallCard?
  private var approval: ApprovalCard?
  private var choice: ChoiceCard?
  private var diff: DiffView?
  private var revertButton: Button?
  private var chips: [ReferenceChip] = []
  private var chipReferences: [AgentReference] = []
  private var proposalButton: Button?
  private var notice: Text?

  init(_ entry: AgentBlockEntry, turn: AgentTurn, actions: ChatTurnActions) {
    entryID = entry.id
    block = entry.block
    self.turn = turn
    self.actions = actions
    super.init()
    child = build(entry.block)
  }

  private func build(_ block: AgentBlock) -> UIElement {
    let spacing = Theme.current.spacing
    switch block {
    case .text(let text):
      let view = MarkdownText(text)
      ChatTurnView.configureLinks(view, turn: { [weak self] in self?.turn }, actions: actions)
      markdown = view
      return view
    case .thinking(let text, let tokens, let seconds, let streaming):
      let view = ThinkingBlock(text: text, isStreaming: streaming, summary: Self.thinkingSummary(tokens, seconds))
      thinking = view
      return view
    case .tool(let tool):
      let card = ToolCallCard(name: tool.name, summary: tool.summary, status: Self.status(tool.status))
      toolCard = card
      let reference = AgentReference.tool(turn: turn.number, callID: tool.callID)
      return DraggableElement(reference) { card }
    case .render(let render):
      return renderView(render)
    case .diff(let record):
      let view = DiffView(title: record.file, lines: DiffLine.lines(old: record.oldText, new: record.newText))
      let button = Button("Revert") { [weak self] in
        guard let self else { return }
        actions.revert(turn, entryID)
      }.buttonStyle(.bordered)
      diff = view
      revertButton = button
      return view
    case .approval(let record):
      let card = ApprovalCard(title: record.title, detail: record.detail) { [weak self] decision in
        guard let self else { return }
        actions.decide(record.id, Self.decision(decision))
      }
      approval = card
      return card
    case .question(let record):
      let card = ChoiceCard(question: record.question, options: record.options.map { ChoiceOption($0.label, description: $0.description) },
                            allowOther: record.allowOther, multiSelect: record.multiSelect) { [weak self] answer in
        guard let self else { return }
        actions.answer(record.id, answer)
      }
      choice = card
      return card
    case .proposal(let proposal):
      let button = Button(proposal.accepted ? "Running Plan" : "Run Plan") { [weak self] in
        guard let self else { return }
        actions.runPlan(turn, entryID)
      }.buttonStyle(.borderedProminent)
      proposalButton = button
      return VStack(alignment: .leading, spacing: spacing.xs) {
        Text(proposal.summary).font(.body)
        PlanChecklist(title: "Proposed plan", items: proposal.steps.map { PlanItem($0) })
        button
      }
    case .interjection(let message):
      let text = MarkdownText(message.text)
      ChatTurnView.configureLinks(text, turn: { [weak self] in self?.turn }, actions: actions)
      markdown = text
      return ChatMessage(role: .user, title: "You", detail: "sent while running") { text }
    case .notice(let text, let isError):
      let view = Text(text).font(.callout).foregroundColor(isError ? .destructive : .secondaryLabel)
      notice = view
      return view
    case .check(let check):
      let reference = AgentReference.check(turn: turn.number, index: check.index)
      let titles = check.passed ? [] : actions.itemActions(reference)
      return ChatBlockViews.check(check, fileURL: actions.fileURL, actions: titles) { [actions] title in
        actions.runItemAction(title, reference)
      }
    case .event(let event):
      return ChatBlockViews.event(event)
    case .relaunch(let reason):
      return ChatBlockViews.relaunch(reason)
    case .change(let change):
      return ChatBlockViews.change(change, resolve: actions.resolveChange)
    }
  }

  private func renderView(_ render: AgentRenderRecord) -> UIElement {
    let spacing = Theme.current.spacing
    let reference = AgentReference.render(turn: turn.number, index: render.index)
    let title = Text("\(render.title) · \(turn.number).\(render.index)").font(.subheadline).foregroundColor(.secondaryLabel)
    let url = actions.fileURL(render.image)
    var body: UIElement = Text("Render unavailable").font(.callout).foregroundColor(.secondaryLabel)
    if let after = NSImage(contentsOf: url) {
      if let before = render.before.flatMap({ NSImage(contentsOf: actions.fileURL($0)) }) {
        body = AgentPreviewComparison(before: before, after: after)
      } else {
        body = Image(nsImage: after).resizable().scaledToFit().frame(maxWidth: 320, maxHeight: 200, alignment: .leading)
      }
    }
    let open = Button("Open") { [weak self] in
      guard let self else { return }
      actions.openReference(reference, turn)
    }.buttonStyle(.borderless)
    return DraggableElement(reference) {
      VStack(alignment: .leading, spacing: spacing.xxs) {
        HStack(spacing: spacing.xs) { title; Spacer(); open }
        body
      }
    }
  }

  /// Takes a new block while the view is outside the tree: the elements catch up in `onMount`.
  func stage(_ block: AgentBlock, turn: AgentTurn) {
    self.block = block
    self.turn = turn
  }

  func update(_ block: AgentBlock, turn: AgentTurn, _ context: UIContext) {
    let old = self.block
    self.turn = turn
    guard old != block else { return }
    self.block = block
    switch block {
    case .text(let text):
      markdown?.setMarkdown(text, context)
    case .thinking(let text, let tokens, let seconds, let streaming):
      thinking?.setText(text, context)
      thinking?.setStreaming(streaming, summary: Self.thinkingSummary(tokens, seconds), context)
    case .tool(let tool):
      guard let card = toolCard else { return }
      card.setStatus(Self.status(tool.status), context)
      card.setSummary(tool.summary, context)
      card.setDuration(tool.duration, context)
      card.setDetail(arguments: AgentPrompts.encode(tool.arguments) ?? "", result: tool.result, context)
      if chipReferences != Array(tool.touched.prefix(12)) {
        chipReferences = Array(tool.touched.prefix(12))
        chips = chipReferences.map(makeChip)
        card.setFooter(zip(chips, chipReferences).map { $0.draggable($1) }, context)
      }
    case .diff(let record):
      diff?.setLines(DiffLine.lines(old: record.oldText, new: record.newText), context)
      diff?.setTitle(record.reverted ? record.file + " · reverted" : record.file, context)
      if let revertButton { revertButton.setDisabled(record.reverted, context) }
    case .approval(let record):
      approval?.setResolved(record.decision.map(Self.decision), context)
    case .question(let record):
      choice?.setResolved(record.answer.map(Self.resolution), context)
    case .proposal(let proposal):
      proposalButton?.setDisabled(proposal.accepted, context)
    case .notice(let text, _):
      notice?.setText(text, context)
    case .render, .interjection, .check, .event, .relaunch, .change:
      setChild(build(block), context)
    }
  }

  static func resolution(_ answer: AgentQuestionRecord.Answer) -> ChoiceResolution {
    answer.cancelled ? .cancelled : .answered(ChoiceAnswer(choices: answer.choices, text: answer.text))
  }

  override func onMount(_ context: UIContext) {
    super.onMount(context)
    if case .diff = block, let diff, let revertButton { diff.setActions([revertButton], context) }
    // Fill in what the constructor could not set without a context.
    let current = block
    block = .notice("", isError: false)
    update(current, turn: turn, context)
  }

  private func makeChip(_ reference: AgentReference) -> ReferenceChip {
    let display = actions.display(reference, nil)
    let chip = ReferenceChip(letter: display.letter, hue: display.hue, label: display.label, state: Self.chipState(display.state))
    chip.onTap = { [weak self] in
      guard let self else { return }
      actions.openReference(reference, turn)
    }
    chip.onHoverChange = { [actions] hovering in actions.hoverReference(hovering ? reference : nil) }
    return chip
  }

  func refreshReferences(_ context: UIContext) {
    markdown?.refreshLinks(context)
    for (chip, reference) in zip(chips, chipReferences) {
      let display = actions.display(reference, nil)
      chip.setLabel(display.label, context)
      chip.setState(Self.chipState(display.state), context)
    }
  }

  static func chipState(_ state: AgentChipState) -> ReferenceChipState {
    switch state {
    case .normal: .normal
    case .renamed(let previous): .renamed(previous: previous)
    case .deleted(let note, _): .deleted(note: note)
    }
  }

  private static func thinkingSummary(_ tokens: Int?, _ seconds: Double?) -> String? {
    var parts: [String] = []
    if let seconds { parts.append(seconds < 10 ? String(format: "Thought for %.1f s", seconds) : "Thought for \(Int(seconds)) s") }
    if let tokens, tokens > 0 { parts.append("~\(tokens) tokens") }
    return parts.isEmpty ? nil : parts.joined(separator: " · ")
  }

  private static func status(_ status: AgentToolStatus) -> ToolCallStatus {
    switch status {
    case .running: .running
    case .waiting: .waiting
    case .succeeded: .succeeded
    case .failed: .failed
    case .denied: .denied
    case .cancelled: .cancelled
    }
  }

  private static func decision(_ decision: ApprovalDecision) -> AgentApprovalDecision {
    switch decision {
    case .allowOnce: .allowOnce
    case .allowForTurn: .allowForTurn
    case .deny: .deny
    }
  }

  private static func decision(_ decision: AgentApprovalDecision) -> ApprovalDecision {
    switch decision {
    case .allowOnce: .allowOnce
    case .allowForTurn: .allowForTurn
    case .deny: .deny
    }
  }
}
