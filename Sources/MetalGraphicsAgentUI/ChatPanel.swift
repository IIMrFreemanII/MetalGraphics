import AppKit
import Foundation
import ImageIO
import MetalGraphicsAgent
import MetalGraphicsAutomation
import MetalGraphicsLib
import UniformTypeIdentifiers

extension AgentTurn: Identifiable {}

/// The agent chat: a transcript of turns streaming in, and a composer whose references are
/// chips. Runs on its window's thread; anything that drives the agent hops to the main actor
/// (`AgentPanelHost.session`), and the transcript follows the chat store's changes. What is the
/// app's own (how a chip looks, what a click opens, the @ items, the selection bar) is the host's.
public final class ChatPanel: SingleChildElement, @unchecked Sendable {
  private enum Token { static let host = 0, store = 1, picking = 2, inbox = 3 }
  fileprivate enum ModelChoice: Hashable { case custom }
  /// The effort picker's entry for a chat with none: the CLI's default.
  fileprivate enum EffortChoice: Hashable { case `default` }
  fileprivate static let models = AgentModels.known

  private let store: AgentChatStore
  public let host: any AgentPanelHost
  private(set) weak var context: UIContext?
  private var executor: ThreadExecutor?

  // Header
  private var header: ChatHeader!
  private let listView: ChatListView
  private let listSlot = SingleChildElement()
  private var listOpen = false
  private let modelPicker = Picker("", selection: AgentModels.defaultModel, content: {
    return ChatPanel.models.map { Text($0.title).tag($0.id) as UIElement } + [Text("Custom…").tag(ModelChoice.custom)]
  })
  private let customModel = TextField("Model ID", text: "", prompt: "Model ID")
  private let customSlot = SingleChildElement()
  private let statusText = Text("").font(.caption).foregroundColor(.secondaryLabel).lineLimit(1)
  private let statusSlot = SingleChildElement()
  private var shownStatus = ""
  private let continuesSlot = SingleChildElement()
  private let sweepSlot = SingleChildElement()
  private var shownSweep: AgentSweepRun?
  private var shownContinues: AgentChatContinuation?
  private var shownParent: AgentChatParent?
  private let queueSlot = SingleChildElement()
  private var shownQueued: [AgentQueuedMessage] = []
  // Transcript
  private var list: VList<AgentTurn>!
  private var transcript: ScrollView!
  private let emptyState: ChatEmptyState
  private let emptySlot = SingleChildElement()
  private var showsEmptyState = false
  private var turnViews: [UUID: ChatTurnView] = [:]
  private var displayedTurns: [AgentTurn] = []
  private var displayedChat: UUID?
  private var displayedRevision = -1
  /// What the header's turn index and the folds were last made from.
  private var indexedTurns: (chat: UUID, count: Int, last: UUID?)?
  private var newestFinished: UUID?
  // Notices
  private let noticeText = Text("").font(.callout).foregroundColor(.destructive)
  private let noticeAction = SingleChildElement()
  private let noticeSlot = SingleChildElement()
  // Composer
  public let composerDocument = TextDocument("")
  public private(set) var editor: TextEditor!
  private let editorController = EditorController()
  private var composer: ChatComposer!
  private let chips = ComposerChips()
  private var attachedImages: [(id: UUID, data: Data)] = []
  private let modePicker = Picker("", selection: AgentMode.auto, content: {
    return AgentMode.allCases.map { Text($0.title).tag($0) as UIElement }
  })
  private let effortPicker = Picker("", selection: EffortChoice.default, content: {
    return [Text("Effort").tag(EffortChoice.default) as UIElement] + AgentEffort.allCases.map { Text($0.shortTitle).tag($0) as UIElement }
  })
  .menuIndicator(.hidden)
  private let selectionSlot = SingleChildElement()
  /// "Also use" toggles for the other connected apps (the Agent app); empty with none.
  private let appsSlot = SingleChildElement()
  private var shownApps: (attachable: [String], attached: [String]) = ([], [])
  private let idleSlot = SingleChildElement()
  private var shownIdle: [AgentEventRecord] = []
  private var pickButton: ToggleChip?
  private let mentionSlot = SingleChildElement()
  private var mention: (range: Range<Int>, query: String)?
  private var mentionDismissedAt: Int?
  /// The `/` popup's state, apart from `mention`'s: the text after the slash, the entries by id, the
  /// app's actions for the chips (read when it opens), and the text it was dismissed at.
  private var slash: String?
  private var slashItems: [String: SlashItem] = [:]
  private var slashActions: [String]?
  private var slashDismissed: String?
  /// The saved prompts, shared by every chat of the store: fetched from the session once, then
  /// read through its thread-safe `snapshot`.
  private var promptLibrary: AgentPromptLibrary?
  private var mentionItems: [String: AgentReference] = [:]
  private var popup: MentionPopup!
  private var running = false
  /// ⌘K: the `/` popup also lists the other chats, until it closes.
  private var paletteMode = false
  // Find in chat (⌘F)
  private let findSlot = SingleChildElement()
  private let findField = TextField("", text: "", prompt: "Find in chat").leadingIcon(.magnifier)
  private let findCount = Text("").font(.caption).foregroundColor(.secondaryLabel).lineLimit(1)
  private var findBar: UIElement!
  private var findOpen = false
  private var findQuery = ""
  private var findMatches: [Int] = []
  private var findIndex = 0

  public init(host: any AgentPanelHost) {
    self.host = host
    let chatStore = host.store
    store = chatStore
    listView = ChatListView(contentMatches: { chatStore.chatIDs(matching: $0) })
    emptyState = ChatEmptyState(content: host.emptyContent())
    super.init()
    let store = self.store
    let spacing = Theme.current.spacing

    header = ChatHeader(modelPicker: modelPicker, effortPicker: effortPicker.help("Effort: how long Claude thinks before it answers"), onToggleList: { [weak self] in self?.toggleList() }, onNewChat: { [weak self] in
      guard let self else { return }
      clearNotice()
      store.select(store.newChat())
      setListOpen(false)
    }, onSummarize: { [weak self] in
      self?.onMainAsync { session, chat in
        _ = try await session.summarizeAndContinue(chat: chat)
      }
    }, onJump: { [weak self] number in self?.jump(toTurn: number) })
    listView.onSelect = { [weak self] id in
      guard let self else { return }
      clearNotice()
      store.select(id)
      setListOpen(false)
    }
    listView.onRename = { [store] id, title in store.rename(id, to: title) }
    listView.onDelete = { [store] id in store.delete(id) }
    listView.onExport = { [weak self] id in self?.chooseExport(id) }
    makeFindBar()
    emptyState.onChoose = { [weak self] prompt in self?.fillComposer(prompt) }
    modelPicker.onSelectionChange = { [weak self] value in
      guard let self, let context else { return }
      modelPicker.setSelection(value, context)
      if value == AnyHashable(ModelChoice.custom) {
        customSlot.setChild(customModel, context)
      } else {
        customSlot.setChild(EmptyElement(), context)
        setModel(value.base as? String)
      }
    }
    customModel.onSubmit = { [weak self] in
      guard let self else { return }
      setModel(customModel.text.trimmingCharacters(in: .whitespacesAndNewlines))
    }
    customModel.onTextChange = { [weak self] value in
      guard let self, let context else { return }
      customModel.setText(value, context)
    }

    list = VList(alignment: .leading, spacing: spacing.sm, items: []) { [weak self] turn in
      guard let self else { return EmptyElement() }
      let view = ChatTurnView(turn, actions: turnActions)
      turnViews[turn.id] = view
      return view
    }
    transcript = ScrollView {
      VStack(alignment: .leading, spacing: 0) {
        list
      }.padding(spacing.sm).frame(maxWidth: .infinity, alignment: .leading)
    }

    // The composer: a text editor whose chips are inline attachments.
    editor = TextEditor(document: composerDocument)
      .lineWrapping(.soft)
      .highlightsCurrentLine(false)
      .attachmentProvider(chips)
      .controller(editorController)
    editor.label = "Message"
    editor.onCommand = { [weak self] command in self?.handle(command) ?? false }
    editor.onTextChange = { [weak self] _ in self?.composerChanged() }
    editor.onSelectionChange = { [weak self] _ in self?.updateMention() }
    editor.onPasteItems = { [weak self] items in self?.attach(items) ?? false }
    editor.onContentHeightChange = { [weak self] height in
      guard let self, let context else { return }
      composer.setEditorHeight(height, context)
    }
    chips.onRemove = { [weak self] id in self?.removeChip(id) }
    chips.onHover = { [host] reference in host.highlight(reference) }
    popup = MentionPopup { [weak self] item in self?.choose(item) }

    modePicker.onSelectionChange = { [weak self] value in
      guard let self, let context, let mode = value.base as? AgentMode, let chat = displayedChat else { return }
      modePicker.setSelection(mode, context)
      Task { @MainActor [host] in host.session.setMode(mode, chat: chat) }
    }
    effortPicker.onSelectionChange = { [weak self] value in
      guard let self, let context, let chat = displayedChat else { return }
      effortPicker.setSelection(value, context)
      let effort = value.base as? AgentEffort
      Task { @MainActor [host] in host.session.setEffort(effort, chat: chat) }
    }
    var accessories: [UIElement] = [modePicker.help("Ask: approve each change · Auto: changes apply live · Plan: read-only until you run the plan")]
    if let pickHelp = host.pickHelp {
      let button = ToggleChip("Pick", isOn: false) { on in AgentPicking.shared.setArmed(on) }
      pickButton = button
      accessories.append(button.help(pickHelp))
    }
    let attachButton = Button("Image…") { [weak self] in self?.chooseImage() }.buttonStyle(.borderless)
      .help("Attach an image (or paste or drop one)")
    composer = ChatComposer(
      editor: editor.font(.system(size: 13)),
      accessories: accessories + [attachButton],
      onSend: { [weak self] in self?.send() },
      onStop: { [weak self] in self?.stop() })

    let composerArea = composer
      .dropDestination(for: AgentReference.self) { [weak self] references, _ in
        guard let self, let context else { return false }
        for reference in references { insertChip(reference, context) }
        return true
      } isTargeted: { [weak self] targeted in
        guard let self, let context else { return }
        composer.setTargeted(targeted, context)
      }
      .dropDestination(for: ExternalItem.self) { [weak self] items, _ in self?.attach(items) ?? false } isTargeted: { [weak self] targeted in
        guard let self, let context else { return }
        composer.setTargeted(targeted, context)
      }

    let column = VStack(alignment: .leading, spacing: 0) {
      header
      customSlot.padding(Inset(horizontal: spacing.md))
      listSlot
      statusSlot.padding(Inset(horizontal: spacing.md))
      sweepSlot.padding(Inset(horizontal: spacing.md))
      continuesSlot.padding(Inset(horizontal: spacing.md))
      findSlot
      ZStack(alignment: .topLeading) {
        transcript.frame(maxWidth: .infinity, maxHeight: .infinity)
        emptySlot
      }.frame(maxWidth: .infinity, maxHeight: .infinity)
      noticeSlot
      mentionSlot.padding(Inset(horizontal: spacing.sm))
      selectionSlot
      appsSlot.padding(Inset(horizontal: spacing.sm))
      queueSlot.padding(Inset(horizontal: spacing.sm))
      idleSlot.padding(Inset(horizontal: spacing.sm))
      composerArea.padding(spacing.sm)
    }
    // ⌥⌘↑ and ⌥⌘↓ step between turns, from anywhere in the panel but the composer (its own handler
    // is nearer and takes them as moves to the document's ends: see `handle(_ command:)`).
    // ⌘F, ⌘K and ⌘L are the panel's too, the composer included.
    child = KeyPressElement(phases: [.down, .repeat], action: { [weak self] press in
      guard let self else { return .ignored }
      if Self.isTurnStep(press) {
        stepTurn(forward: press.key == .downArrow)
        return .handled
      }
      if Self.isCommandKey(press) {
        switch press.key.character.lowercased() {
        case "f": openFind()
        case "k": openPalette()
        case "l": focusComposer()
        default: return .ignored
        }
        return .handled
      }
      return .ignored
    }) { column }
    findSlot.child = EmptyElement()
    listSlot.child = EmptyElement()
    statusSlot.child = EmptyElement()
    continuesSlot.child = EmptyElement()
    sweepSlot.child = EmptyElement()
    queueSlot.child = EmptyElement()
    selectionSlot.child = host.makeSelectionBar(insert: { [weak self] references in self?.insertReferences(references) }) ?? EmptyElement()
    appsSlot.child = EmptyElement()
    idleSlot.child = EmptyElement()
    noticeSlot.child = EmptyElement()
    mentionSlot.child = EmptyElement()
    customSlot.child = EmptyElement()
    emptySlot.child = EmptyElement()
  }

  // MARK: - Mounting and observing

  public override func mount(_ context: UIContext) {
    self.context = context
    host.changes?.add(self, token: Token.host)
    executor = ThreadState.current.executor
    store.changes.add(self, token: Token.store)
    AgentPicking.shared.changes.add(self, token: Token.picking)
    AgentComposerInbox.shared.changes.add(self, token: Token.inbox)
    fetchPromptLibrary()
  }

  public override func onMount(_ context: UIContext) {
    refreshFromHost(context)
    refreshChat(context)
  }

  public override func unmount(_ context: UIContext) {
    store.changes.remove(self)
    host.changes?.remove(self)
    AgentPicking.shared.changes.remove(self)
    AgentComposerInbox.shared.changes.remove(self)
    host.highlight(nil)
    self.context = nil
  }

  public override func __modelDidChange(_ token: Int, _ animated: Bool) {
    guard let context else { return }
    switch token {
    case Token.host: refreshFromHost(context)
    case Token.store: refreshChat(context)
    case Token.picking:
      pickButton?.setIsOn(AgentPicking.shared.armed, context)
      for reference in AgentPicking.shared.take() { insertChip(reference, context) }
    case Token.inbox:
      for reference in AgentComposerInbox.shared.take() { insertChip(reference, context) }
    default: super.__modelDidChange(token, animated)
    }
  }

  /// The app's state changed: chips show current names and deleted items, and the empty state its prompts.
  private func refreshFromHost(_ context: UIContext) {
    for view in turnViews.values { view.refreshReferences(context) }
    chips.refresh(host: host, chat: store.chat(displayedChat ?? store.selectedChatID), context)
    emptyState.setPrompts(host.emptyContent().prompts, context)
    updateApps(store.chat(displayedChat ?? store.selectedChatID) ?? store.selectedChat, context)
  }

  /// The "Also use" row: rebuilt only when the attachable apps or the chat's attached ones change.
  /// Both are read on this thread: the host's list is thread-safe, the attached ones come from the store.
  private func updateApps(_ chat: AgentChat, _ context: UIContext) {
    let attachable = host.attachableApps
    let attached = chat.attached
    guard attachable != shownApps.attachable || attached != shownApps.attached else { return }
    shownApps = (attachable, attached)
    guard !attachable.isEmpty else {
      appsSlot.setChild(EmptyElement(), context)
      return
    }
    let spacing = Theme.current.spacing
    let chatID = chat.id
    var row: [UIElement] = [Text("Also use").font(.caption).foregroundColor(.secondaryLabel)]
    for app in attachable {
      let on = attached.contains(app)
      row.append(ToggleChip(app, isOn: on) { [host] value in host.setAttached(app, value, chat: chatID) })
    }
    appsSlot.setChild(HStack(spacing: spacing.xs) { return row }.padding(Inset(vertical: spacing.xxs)), context)
  }

  /// Puts a chip for each reference in the composer, in order.
  func insertReferences(_ references: [AgentReference]) {
    guard let context else { return }
    for reference in references { insertChip(reference, context) }
  }

  /// A starter prompt: replaces the composer's text, focuses it, sends nothing.
  public func fillComposer(_ text: String) {
    guard let context else { return }
    chips.removeAll()
    composerDocument.setText(text)
    editor.select(text.utf16.count..<text.utf16.count)
    editorController.focus()
    updateSendButton(context)
  }

  // MARK: - Chat list

  private func toggleList() { setListOpen(!listOpen) }

  public func setListOpen(_ open: Bool) {
    guard let context, open != listOpen else { return }
    listOpen = open
    if open {
      listView.reset(context)
      listView.update(store.summaries, selected: displayedChat ?? store.selectedChatID, now: Date(), context)
      listSlot.setChild(listView, context)
    } else {
      listSlot.setChild(EmptyElement(), context)
    }
  }

  private func refreshChat(_ context: UIContext) {
    let chat = store.selectedChat
    header.setTitle(chat.displayTitle, context)
    header.setContext(chat.contextUsage, context)
    if chat.sweep != shownSweep {
      shownSweep = chat.sweep
      sweepSlot.setChild(chat.sweep.map { SweepReportView.make($0, actions: sweepActions(for: chat.id)) } ?? EmptyElement(), context)
    }
    if chat.continues != shownContinues || chat.parent != shownParent {
      shownContinues = chat.continues
      shownParent = chat.parent
      if let parent = chat.parent {
        let target = parent.chatID
        continuesSlot.setChild(Button(action: { [weak self] in
          guard let self, store.chat(target) != nil else { return }
          clearNotice()
          store.select(target)
        }) {
          Text("Branched from “\(parent.title)” · turn \(parent.turn)").font(.caption).foregroundColor(.secondaryLabel).lineLimit(1)
        }.buttonStyle(.plain), context)
      } else if let previous = chat.continues {
        let target = previous.chatID
        continuesSlot.setChild(Button(action: { [weak self] in
          guard let self, store.chat(target) != nil else { return }
          clearNotice()
          store.select(target)
        }) {
          Text("Continues “\(previous.title)”").font(.caption).foregroundColor(.secondaryLabel).lineLimit(1)
        }.buttonStyle(.plain), context)
      } else {
        continuesSlot.setChild(EmptyElement(), context)
      }
    }
    if listOpen { listView.update(store.summaries, selected: chat.id, now: Date(), context) }
    let switched = displayedChat != chat.id
    if switched {
      displayedChat = chat.id
      newestFinished = nil
      turnViews.removeAll()
      displayedTurns = []
      displayedRevision = -1
      list.setItems([], context)
    }
    modePicker.setSelection(chat.mode, context)
    effortPicker.setSelection(chat.effort.map(AnyHashable.init) ?? AnyHashable(EffortChoice.default), context)
    let modelID = AgentModels.resolved(chat.model)
    if Self.models.contains(where: { $0.id == modelID }) {
      if modelPicker.selection != AnyHashable(ModelChoice.custom) || chat.model == nil { modelPicker.setSelection(modelID, context) }
    } else {
      modelPicker.setSelection(ModelChoice.custom, context)
      customModel.setText(modelID, context)
      customSlot.setChild(customModel, context)
    }

    updateApps(chat, context)
    running = chat.runningTurn != nil
    if chat.queued != shownQueued {
      shownQueued = chat.queued
      updateQueue(chat.queued, context)
    }
    composer.setRunning(running, context)
    updateSendButton(context)
    let idle = chat.idleEvents ?? []
    if idle != shownIdle {
      shownIdle = idle
      updateIdleEvents(idle, context)
    }
    let status = running ? (store.status ?? "Working…") : (store.persistenceError ?? "")
    if status != shownStatus {
      shownStatus = status
      statusText.setText(status, context)
      statusSlot.setChild(status.isEmpty ? EmptyElement() : statusText, context)
    }
    if chat.turns.isEmpty != showsEmptyState {
      showsEmptyState = chat.turns.isEmpty
      emptySlot.setChild(showsEmptyState ? emptyState : EmptyElement(), context)
    }

    guard switched || chat.revision != displayedRevision else { return }
    displayedRevision = chat.revision
    if findOpen { refreshFind(chat, keepingTurn: !switched, context) }
    let wasAtBottom = transcript.scrollableSize.y - transcript.offset.y <= Theme.current.spacing.lg
    let oldIDs = displayedTurns.map(\.id)
    let newIDs = chat.turns.map(\.id)
    if oldIDs != newIDs {
      if newIDs.count == oldIDs.count + 1, newIDs.starts(with: oldIDs), let appended = chat.turns.last {
        list.insertRow(appended, at: oldIDs.count, context)
      } else {
        let present = Set(newIDs)
        turnViews = turnViews.filter { present.contains($0.key) }
        list.setItems(chat.turns, context)
      }
    }
    let previous = Dictionary(uniqueKeysWithValues: displayedTurns.map { ($0.id, $0) })
    // The default fold depends on which turn is the newest finished one: when that moves (a turn
    // finished, or was added after one), the turns it moved between re-apply their fold.
    let newest = chat.turns.last { $0.status.isTerminal && !$0.rewound }?.id
    var refold: Set<UUID> = []
    if newest != newestFinished {
      refold = Set([newestFinished, newest].compactMap { $0 })
      newestFinished = newest
    }
    if oldIDs != newIDs, oldIDs.count < newIDs.count, let before = oldIDs.last { refold.insert(before) }
    for turn in chat.turns {
      guard let view = turnViews[turn.id] else { continue }
      if turn != previous[turn.id] || refold.contains(turn.id) { view.update(turn, context) } else { view.updateFooter(turn, context) }
    }
    displayedTurns = chat.turns
    let last = chat.turns.last?.id
    if indexedTurns?.chat != chat.id || indexedTurns?.count != chat.turns.count || indexedTurns?.last != last {
      indexedTurns = (chat.id, chat.turns.count, last)
      header.setTurns(chat.turns.map { (number: $0.number, title: Self.indexTitle($0.message.text)) }, context)
    }
    if switched || wasAtBottom {
      context.afterLayout { [weak self, weak context] in
        guard let self, let context, self.context === context else { return }
        let bottom = transcript.scrollableSize
        if transcript.offset != bottom { transcript.scrollTo(offset: bottom, context) }
      }
    }
  }

  // MARK: - Queued messages

  /// One row per message waiting for the running turn to end; rebuilt only when the queue changes.
  private func updateQueue(_ queued: [AgentQueuedMessage], _ context: UIContext) {
    guard !queued.isEmpty else {
      queueSlot.setChild(EmptyElement(), context)
      return
    }
    let spacing = Theme.current.spacing
    let rows: [UIElement] = queued.map { entry in
      let line = entry.text.split(whereSeparator: \.isNewline).first.map { $0.trimmingCharacters(in: .whitespaces) } ?? ""
      let shown = line.count > 50 ? String(line.prefix(49)) + "…" : line
      return HStack(spacing: spacing.xs) {
        Text("Queued").font(.caption).foregroundColor(.secondaryLabel)
        Text(shown).font(.callout).lineLimit(1)
        Spacer()
        Button("Edit") { [weak self] in self?.editQueued(entry.id) }.buttonStyle(.borderless)
        Button(action: { [weak self] in self?.removeQueued(entry.id) }) {
          Image(icon: .xmark).frame(width: 20, height: 20)
        }.buttonStyle(.borderless).help("Remove from queue")
      }
    }
    queueSlot.setChild(VStack(alignment: .leading, spacing: spacing.xxs) { return rows }
      .padding(Inset(vertical: spacing.xxs)), context)
  }

  /// Takes a message off the queue (by its id, so a stale row cannot remove another).
  private func removeQueued(_ id: UUID, then: (@Sendable (AgentQueuedMessage) -> Void)? = nil) {
    guard let chat = displayedChat else { return }
    Task { @MainActor [host] in
      guard let index = host.store.chat(chat)?.queued.firstIndex(where: { $0.id == id }),
            let entry = host.session.unqueue(at: index, chat: chat) else { return }
      then?(entry)
    }
  }

  /// Puts a queued message back in the composer, chips and all, and takes it off the queue.
  private func editQueued(_ id: UUID) {
    removeQueued(id) { [weak self] entry in
      self?.executor?.post { [weak self] in self?.fill(text: entry.text, references: entry.references) }
    }
  }

  /// Edit and resend: rewinds to before the turn, then puts its message back in the composer.
  /// Nothing is sent; the user changes it and sends.
  private func edit(_ turn: AgentTurn) {
    guard let chat = displayedChat else { return }
    let text = turn.message.text
    let references = turn.message.references.map(\.reference)
    Task { @MainActor [host, weak self] in
      do {
        try host.session.rewind(chat: chat, toBefore: turn.number)
        self?.executor?.post { [weak self] in self?.fill(text: text, references: references) }
      } catch { self?.post(error) }
    }
  }

  /// Replaces the composer's content with `text`, its markdown reference links turned back into
  /// chips, and a chip at the end for each reference the text does not link. Sends nothing.
  func fill(text: String, references: [AgentReference]) {
    guard let context else { return }
    chips.removeAll()
    composerDocument.setText("")
    var used = insertConverted(text, context)
    for reference in references where used.insert(reference).inserted { insertChip(reference, context) }
    editorController.focus()
    updateSendButton(context)
  }

  /// Inserts `text` at the caret, its markdown reference links turned into chips; returns the references
  /// that became chips.
  @discardableResult
  private func insertConverted(_ text: String, _ context: UIContext) -> Set<AgentReference> {
    var used: Set<AgentReference> = []
    let source = text as NSString
    var cursor = 0
    if let link = try? NSRegularExpression(pattern: "\\[([^\\]]*)\\]\\((mg://[^)]*)\\)") {
      for match in link.matches(in: text, range: NSRange(location: 0, length: source.length)) {
        guard let reference = AgentReference.parse(source.substring(with: match.range(at: 2))) else { continue }
        let before = source.substring(with: NSRange(location: cursor, length: match.range.location - cursor))
        if !before.isEmpty { _ = editor.perform(.insertText(before)) }
        insertChip(reference, label: source.substring(with: match.range(at: 1)), context, spaced: false)
        used.insert(reference)
        cursor = match.range.location + match.range.length
      }
    }
    let rest = source.substring(from: cursor)
    if !rest.isEmpty { _ = editor.perform(.insertText(rest)) }
    return used
  }

  /// ↩ sends (a message sent while Claude works reaches it at its next step); ⌥↩ while a turn
  /// runs queues the message for after it.
  func submit(optionHeld: Bool) {
    if optionHeld && running { queue() } else { send() }
  }

  private func queue() {
    guard let context, let chat = displayedChat else { return }
    let (text, references) = composedMessage()
    guard !text.trimmingCharacters(in: .whitespacesAndNewlines).isEmpty else { return }
    composerDocument.setText("")
    chips.removeAll()
    closeMention()
    clearNotice()
    updateSendButton(context)
    // Images are not queued: they stay attached to the composer.
    Task { @MainActor [host] in host.session.queue(.init(text: text, references: references), chat: chat) }
  }

  // MARK: - Idle events

  /// App events that arrived while no turn ran, as chips above the composer. A click puts the event
  /// in the draft as a reference and removes the chip.
  private func updateIdleEvents(_ events: [AgentEventRecord], _ context: UIContext) {
    guard !events.isEmpty else {
      idleSlot.setChild(EmptyElement(), context)
      return
    }
    let spacing = Theme.current.spacing
    let chips: [UIElement] = events.suffix(6).map { event in
      let chip = ReferenceChip(letter: AgentReferenceKind.event.letter, hue: AgentReferenceKind.event.hue, label: event.title)
      chip.onTap = { [weak self] in self?.attachEvent(event) }
      return chip
    }
    idleSlot.setChild(HStack(spacing: spacing.xs) { return chips }.padding(Inset(vertical: spacing.xxs)), context)
  }

  private func attachEvent(_ event: AgentEventRecord) {
    guard let context, let chat = displayedChat else { return }
    insertChip(.event(event.id), label: event.title, context)
    Task { @MainActor [host] in host.session.dismissEvent(event.id, chat: chat) }
  }

  // MARK: - Actions on turns

  private var turnActions: ChatTurnActions {
    var actions = ChatTurnActions(
      openReference: { [weak self] reference, turn in self?.open(reference, from: turn) },
      hoverReference: { [host] reference in host.highlight(reference) },
      decide: { [host] id, decision in Task { @MainActor in host.session.decide(id, decision) } },
      undo: { [weak self] turn in self?.onMain { session, chat in try session.undo(turn: turn.id, chat: chat) } },
      rewind: { [weak self] turn in self?.onMain { session, chat in try session.rewind(chat: chat, toBefore: turn.number) } },
      runPlan: { [weak self] turn, block in self?.onMainAsync { session, chat in try await session.runPlan(chat: chat, turn: turn.id, block: block) } },
      revert: { [weak self] turn, block in self?.onMain { session, chat in try session.revertDiff(chat: chat, turn: turn.id, block: block) } },
      resolveChange: { [weak self] id, accept in self?.onMain { session, chat in try session.resolveChange(id, accept: accept, chat: chat) } },
      display: { [weak self] reference, sent in
        guard let self else { return AgentChipDisplay(letter: "?", hue: .gray, label: "?", state: .normal) }
        let chat = store.chat(displayedChat ?? store.selectedChatID)
        let label = sent ?? chat?.turns.lazy.flatMap(\.message.references).first { $0.reference == reference }?.label
        return host.display(reference, chat: chat, sentLabel: label)
      },
      fileURL: { [store, weak self] name in store.fileURL(chat: self?.displayedChat ?? store.selectedChatID, name: name) },
      canUndo: { [host] turn in host.canUndo(turn) })
    actions.itemActions = { [host] reference in host.actionTitles(for: [reference]) }
    actions.runItemAction = { [host] title, reference in host.performAction(title, on: [reference]) }
    actions.answer = { [host] id, answer in
      Task { @MainActor in try? host.session.answer(id, choices: answer.choices, text: answer.text) }
    }
    actions.verify = { [weak self] turn in
      self?.onMainAsync { session, chat in try await session.verify(chat: chat, turn: turn.number) }
    }
    actions.edit = { [weak self] turn in self?.edit(turn) }
    actions.savePrompt = { [weak self] turn in self?.savePrompt(turn) }
    actions.branch = { [weak self] turn in
      self?.onMain { session, chat in _ = try session.branch(chat: chat, turn: turn.number) }
    }
    actions.isFolded = { [store, weak self] turn in
      store.chat(self?.displayedChat ?? store.selectedChatID)?.isFolded(turn) ?? false
    }
    actions.setFolded = { [weak self] turn, folded in self?.setFolded(turn, folded) }
    // The session is main-actor; a frame thread reads the store: no turn of the chat is running.
    actions.canVerify = { [store, weak self] _ in
      guard let chat = store.chat(self?.displayedChat ?? store.selectedChatID) else { return false }
      return !chat.turns.contains { $0.status == .running }
    }
    return actions
  }

  /// Saves the turn's message in the prompt library under its first line, and says how to use it.
  private func savePrompt(_ turn: AgentTurn) {
    let text = turn.message.text
    Task { @MainActor [host, weak self] in
      let prompt = host.session.prompts.save(name: "", text: text)
      guard !prompt.text.isEmpty else { return }
      self?.executor?.post { [weak self] in
        guard let self, let context else { return }
        showNotice("Saved as prompt “\(prompt.name)”: type / to use it", action: nil, isError: false, context)
      }
    }
  }

  private func setFolded(_ turn: AgentTurn, _ folded: Bool) {
    onMain { session, chat in session.store.updateTurn(chat, turn: turn.id) { $0.folded = folded } }
  }

  /// The first line of a message, cut to 40 characters, for the turn index.
  static func indexTitle(_ message: String) -> String {
    let line = message.split(whereSeparator: \.isNewline).first.map { $0.trimmingCharacters(in: .whitespaces) } ?? ""
    return line.count > 40 ? String(line.prefix(39)) + "…" : line
  }

  /// The turn index: unfolds the turn if it is folded, and scrolls to it.
  private func jump(toTurn number: Int) {
    guard let context, let chat = store.chat(displayedChat ?? store.selectedChatID), let turn = chat.turn(number),
          let view = turnViews[turn.id] else { return }
    if chat.isFolded(turn) { setFolded(turn, false) }
    scroll(to: view, context)
  }

  /// ⌥⌘↑ and ⌥⌘↓: the turn above or below the one nearest the top of the view. Only scrolls.
  func stepTurn(forward: Bool) {
    guard let context else { return }
    let spacing = Theme.current.spacing
    var top = spacing.sm
    var tops: [(view: ChatTurnView, top: Float)] = []
    for turn in displayedTurns {
      guard let view = turnViews[turn.id] else { continue }
      tops.append((view, top))
      top += view.getSize().y + spacing.sm
    }
    guard !tops.isEmpty else { return }
    let offset = transcript.offset.y
    // The turn whose top is nearest the top of the view.
    let current = tops.indices.min { abs(tops[$0].top - offset) < abs(tops[$1].top - offset) } ?? 0
    let next = forward ? min(tops.count - 1, current + 1) : max(0, current - 1)
    scroll(to: tops[next].view, context)
  }

  /// Runs `body` on the main actor with the session and the shown chat; errors become the notice.
  private func onMain(_ body: @escaping @MainActor (AgentSession, UUID) throws -> Void) {
    guard let chat = displayedChat else { return }
    Task { @MainActor [host, weak self] in
      do { try body(host.session, chat) } catch { self?.post(error) }
    }
  }

  private func onMainAsync(_ body: @escaping @MainActor (AgentSession, UUID) async throws -> Void) {
    guard let chat = displayedChat else { return }
    Task { @MainActor [host, weak self] in
      do { try await body(host.session, chat) } catch { self?.post(error) }
    }
  }

  /// What the sweep card's buttons do. Pause, resume and cancel act on the run through the host; Fix with Claude opens a
  /// new chat with the finding in its composer; the report opens in the user's editor.
  private func sweepActions(for chatID: UUID) -> SweepActions {
    var actions = SweepActions()
    actions.display = { [weak self] reference in
      guard let self else { return AgentChipDisplay(letter: "?", hue: .gray, label: reference.id) }
      return self.host.display(reference, chat: self.store.chat(chatID), sentLabel: nil)
    }
    actions.open = { [host, store] reference in host.open(reference, chat: store.chat(chatID)) }
    actions.hover = { [host] reference in host.highlight(reference) }
    func control(_ body: @escaping @MainActor (AgentPanelHost, UUID) -> Void) -> () -> Void {
      { [host, store] in
        guard let id = store.chat(chatID)?.sweep?.id else { return }
        Task { @MainActor in body(host, id) }
      }
    }
    actions.pause = control { $0.pauseSweep($1) }
    actions.resume = control { $0.resumeSweep($1) }
    actions.cancel = control { $0.cancelSweep($1) }
    actions.fix = { [host, weak self] finding in
      Task { @MainActor [weak self] in
        host.session.store.select(host.session.store.newChat())
        self?.executor?.post { [weak self] in self?.fill(text: "Fix this: \(finding.note)", references: [finding.item]) }
      }
    }
    actions.openReport = { [store] in
      guard let path = store.chat(chatID)?.sweep?.reportPath else { return }
      Task { @MainActor in NSWorkspace.shared.open(URL(fileURLWithPath: path)) }
    }
    return actions
  }

  private func post(_ error: Error) {
    let message = error.localizedDescription
    executor?.post { [weak self] in
      guard let self, let context else { return }
      showNotice(message, action: nil, context)
    }
  }

  private func open(_ reference: AgentReference, from turn: AgentTurn) {
    guard let context else { return }
    let chat = store.chat(displayedChat ?? store.selectedChatID)
    let display = host.display(reference, chat: chat, sentLabel: nil)
    if case .deleted(let note, let deletingTurn) = display.state, let deletingTurn {
      showNotice(note + ".", action: ("Rewind to Before Turn \(deletingTurn)", { [weak self] in
        self?.onMain { session, chat in try session.rewind(chat: chat, toBefore: deletingTurn) }
      }), context)
      return
    }
    switch reference.kind {
    case .turn:
      guard let target = chat?.turn(reference.turn ?? 0), let view = turnViews[target.id] else { return }
      scroll(to: view, context)
    case .tool:
      guard let target = chat?.turn(reference.turn ?? 0), let view = turnViews[target.id] else { return }
      if let card = view.toolCard(reference.id) { card.setIsExpanded(true, context) }
      scroll(to: view, context)
    default:
      host.open(reference, chat: chat)
    }
  }

  /// Scrolls the transcript so the turn's top is at the top: the heights of the turns above it.
  private func scroll(to view: ChatTurnView, _ context: UIContext) {
    context.afterLayout { [weak self, weak view, weak context] in
      guard let self, let view, let context else { return }
      let spacing = Theme.current.spacing
      var top = spacing.sm
      for turn in displayedTurns {
        guard let other = turnViews[turn.id], other !== view else { break }
        top += other.getSize().y + spacing.sm
      }
      transcript.scrollTo(offset: float2(0, max(0, top)), context)
    }
  }

  // MARK: - Notices

  private func showNotice(_ message: String, action: (title: String, run: () -> Void)?, isError: Bool = true, _ context: UIContext) {
    noticeText.setText(message, context)
    noticeText.setForegroundColor(isError ? .destructive : .secondaryLabel, context)
    if let action {
      noticeAction.setChild(Button(action.title) { [weak self] in
        action.run()
        self?.clearNotice()
      }.buttonStyle(.bordered), context)
    } else {
      noticeAction.setChild(EmptyElement(), context)
    }
    let spacing = Theme.current.spacing
    noticeSlot.setChild(HStack(spacing: spacing.xs) {
      noticeText
      Spacer()
      noticeAction
      Button("Dismiss") { [weak self] in self?.clearNotice() }.buttonStyle(.borderless)
    }.padding(Inset(vertical: spacing.xs, horizontal: spacing.sm)), context)
  }

  private func clearNotice() {
    guard let context else { return }
    noticeSlot.setChild(EmptyElement(), context)
  }

  // MARK: - Composer

  private func setModel(_ model: String?) {
    guard let chat = displayedChat else { return }
    Task { @MainActor [host] in host.session.setModel(model, chat: chat) }
  }

  private func composerChanged() {
    guard let context else { return }
    updateSendButton(context)
    updateMention()
  }

  private func updateSendButton(_ context: UIContext) {
    let hasText = composerDocument.string.contains { !$0.isWhitespace && $0 != "\u{FFFC}" } || !chips.isEmpty
    composer.setCanSend(hasText || !attachedImages.isEmpty, context)
    composer.setNotice(running ? "Messages you send now reach Claude at its next step. ⌥↩ queues one for after this turn." : nil, context)
  }

  private static func isCommandKey(_ press: KeyPress) -> Bool {
    press.modifiers.intersection([.command, .option, .shift, .control]) == [.command]
  }

  private static func isTurnStep(_ press: KeyPress) -> Bool {
    (press.key == .upArrow || press.key == .downArrow) && press.modifiers.intersection([.command, .option, .shift, .control]) == [.command, .option]
  }

  private func handle(_ command: EditorCommand) -> Bool {
    // ⌥⌘↑ and ⌥⌘↓ reach the composer as ⌘↑ and ⌘↓ (move to the document's ends): the held keys tell them apart.
    if case .move(.document, let forward, false) = command, NSEvent.modifierFlags.contains([.command, .option]) {
      stepTurn(forward: forward)
      return true
    }
    // The `/` popup with nothing to choose leaves ↩ and the arrows to the composer: "/usr/bin broke" sends.
    if mention != nil || slash != nil {
      let empty = slash != nil && popup.selectedItem == nil
      switch command {
      case .move(.visualLine, let forward, false) where !empty:
        if let context { popup.moveSelection(by: forward ? 1 : -1, context) }
        return true
      case .insertNewline where !empty, .insertTab where !empty:
        popup.chooseSelected()
        return true
      case .cancel:
        if let slash { slashDismissed = slash } else { mentionDismissedAt = mention?.range.lowerBound }
        closeMention()
        return true
      default:
        break
      }
    }
    if case .insertNewline = command {
      submit(optionHeld: NSEvent.modifierFlags.contains(.option))
      return true
    }
    if case .cancel = command, running {
      stop()
      return true
    }
    return false
  }

  /// Finds "@query" just before the caret and shows the popup for it.
  private func updateMention() {
    guard let context else { return }
    let selection = editor.state.selection.primary.range
    guard selection.isEmpty else { closeMention(); return }
    let caret = selection.lowerBound
    if caret <= SlashCommands.maxQueryLength + 1, updateSlash(caret: caret, context) { return }
    slashDismissed = nil
    if slash != nil { closeMention() }
    let start = max(0, caret - 64)
    let before = composerDocument.substring(start..<caret)
    guard let at = before.lastIndex(of: "@") else { closeMention(); return }
    let query = String(before[before.index(after: at)...])
    let prefix = before[..<at]
    guard query.allSatisfy({ !$0.isWhitespace && $0 != "\u{FFFC}" }),
          prefix.last.map({ $0.isWhitespace || $0 == "\u{FFFC}" }) ?? true else { closeMention(); return }
    let offset = caret - query.utf16.count - 1
    if mentionDismissedAt == offset { return }
    mentionDismissedAt = nil
    mention = (offset..<caret, query)
    guard let chat = store.chat(displayedChat ?? store.selectedChatID) else { return }
    let results = host.referenceCandidates(query: query, chat: chat)
    mentionItems = Dictionary(results.map { ($0.item.id, $0.reference) }, uniquingKeysWith: { first, _ in first })
    popup.setItems(results.map(\.item), context)
    mentionSlot.setChild(popup, context)
  }

  private func closeMention() {
    guard mention != nil || slash != nil, let context else { return }
    mention = nil
    slash = nil
    slashActions = nil
    paletteMode = false
    mentionSlot.setChild(EmptyElement(), context)
  }

  // MARK: - ⌘K, ⌘L

  /// ⌘L: the composer takes the keys.
  public func focusComposer() {
    editorController.focus()
  }

  /// ⌘K: the composer's `/` popup with the other chats listed first. A composer with text keeps it
  /// and only takes focus.
  public func openPalette() {
    guard let context else { return }
    editorController.focus()
    guard composerDocument.string.isEmpty, chips.isEmpty else { return }
    paletteMode = true
    composerDocument.setText("/")
    editor.select(1..<1)
    updateMention()
    if slash == nil { paletteMode = false }
    updateSendButton(context)
  }

  /// The chats the palette offers: all but the shown one, newest first, with the time of the last change.
  private func paletteChats(except current: UUID) -> [(id: UUID, title: String, detail: String)] {
    let now = Date()
    return store.summaries.filter { $0.id != current }.sorted { $0.updated > $1.updated }
      .map { (id: $0.id, title: $0.title, detail: listView.timeLabel($0.updated, now: now)) }
  }

  // MARK: - Find in chat

  private func makeFindBar() {
    let spacing = Theme.current.spacing
    findField.onTextChange = { [weak self] value in
      guard let self, let context else { return }
      findField.setText(value, context)
      findQuery = value
      runFind(jump: true, context)
    }
    findField.onSubmit = { [weak self] in self?.stepFind(forward: !NSEvent.modifierFlags.contains(.shift)) }
    let previous = Button(action: { [weak self] in self?.stepFind(forward: false) }) { AnimatedIcon(.chevronLeft) }
      .buttonStyle(.borderless).help("Previous match")
    let next = Button(action: { [weak self] in self?.stepFind(forward: true) }) { AnimatedIcon(.chevronRight) }
      .buttonStyle(.borderless).help("Next match")
    findBar = VStack(alignment: .leading, spacing: 0) {
      HStack(spacing: spacing.xs) {
        findField.frame(maxWidth: .infinity)
        findCount.frame(width: 64, alignment: .leading)
        previous
        next
      }.padding(Inset(vertical: spacing.xs, horizontal: spacing.md))
      Divider(thickness: 0.5)
    }.frame(maxWidth: .infinity, alignment: .leading).background(.windowBackground)
      .onKeyPress(.escape) { [weak self] in
        self?.closeFind()
        return .handled
      }
  }

  /// ⌘F: shows the find bar over the transcript and focuses its field.
  public func openFind() {
    guard let context else { return }
    if !findOpen {
      findOpen = true
      findSlot.setChild(findBar, context)
    }
    context.afterLayout { [weak self, weak context] in
      guard let self, let context, findOpen else { return }
      findField.setFocused(true, context)
    }
  }

  /// Esc: hides the bar and gives the composer the keys.
  public func closeFind() {
    guard let context, findOpen else { return }
    findOpen = false
    findSlot.setChild(EmptyElement(), context)
    findField.setText("", context)
    findQuery = ""
    findMatches = []
    findIndex = 0
    findCount.setText("", context)
    editorController.focus()
  }

  /// Return or ›: the next matching turn; ⇧Return or ‹: the one before. Wraps around.
  public func stepFind(forward: Bool) {
    guard let context, !findMatches.isEmpty else { return }
    findIndex = (findIndex + (forward ? 1 : -1) + findMatches.count) % findMatches.count
    showFindCount(context)
    jump(toTurn: findMatches[findIndex])
  }

  private func runFind(jump shouldJump: Bool, _ context: UIContext) {
    guard let chat = store.chat(displayedChat ?? store.selectedChatID) else { return }
    findMatches = AgentChatSearch.matches(chat, query: findQuery)
    findIndex = 0
    showFindCount(context)
    if shouldJump, let first = findMatches.first { jump(toTurn: first) }
  }

  /// The chat changed under an open bar: the matches again, staying on the same turn when it still matches.
  private func refreshFind(_ chat: AgentChat, keepingTurn: Bool, _ context: UIContext) {
    let current = keepingTurn && findIndex < findMatches.count ? findMatches[findIndex] : nil
    let matches = AgentChatSearch.matches(chat, query: findQuery)
    guard matches != findMatches else { return }
    findMatches = matches
    findIndex = current.flatMap { matches.firstIndex(of: $0) } ?? 0
    showFindCount(context)
  }

  private func showFindCount(_ context: UIContext) {
    let blank = findQuery.trimmingCharacters(in: .whitespacesAndNewlines).isEmpty
    findCount.setText(blank ? "" : findMatches.isEmpty ? "No matches" : "\(findIndex + 1) of \(findMatches.count)", context)
  }

  // MARK: - Export

  /// "Export as Markdown…" in the chat list: asks where, then writes the chat.
  private func chooseExport(_ id: UUID) {
    guard let chat = store.chat(id) else { return }
    let name = chat.displayTitle.replacingOccurrences(of: "/", with: "-").replacingOccurrences(of: ":", with: "-")
    Task { @MainActor [weak self] in
      let panel = NSSavePanel()
      panel.nameFieldStringValue = name + ".md"
      if let type = UTType(filenameExtension: "md") { panel.allowedContentTypes = [type] }
      panel.canCreateDirectories = true
      guard panel.runModal() == .OK, let url = panel.url else { return }
      self?.executor?.post { [weak self] in self?.exportChat(id, to: url) }
    }
  }

  /// Writes the chat as Markdown to `url` and says so in the notice.
  func exportChat(_ id: UUID, to url: URL) {
    guard let context, let chat = store.chat(id) else { return }
    do {
      let written = try AgentChatExport.write(chat, store: store, to: url)
      showNotice("Exported to \(written.lastPathComponent)", action: nil, isError: false, context)
    } catch {
      showNotice("Could not export the chat: \(error.localizedDescription)", action: nil, isError: true, context)
    }
  }

  // MARK: - Slash commands

  /// "/query" from the start of the composer to the caret: shows the `/` popup in the `@` popup's place.
  /// False when the text is not a slash command (it holds a line break, a chip or an @).
  private func updateSlash(caret: Int, _ context: UIContext) -> Bool {
    let before = composerDocument.substring(0..<caret)
    guard before.hasPrefix("/"), !before.contains(where: { $0 == "\n" || $0 == "\u{FFFC}" || $0 == "@" }) else { return false }
    let query = String(before.dropFirst())
    if slashDismissed == query {
      if slash != nil { closeMention() }
      return true
    }
    slashDismissed = nil
    mention = nil
    guard let chat = store.chat(displayedChat ?? store.selectedChatID) else { return true }
    if promptLibrary == nil { fetchPromptLibrary() }
    // The app's actions are read when the popup opens: they depend on the chips, not on the query.
    let actions = slashActions ?? host.actionTitles(for: composedMessage().references)
    slashActions = actions
    slash = query
    let results = SlashCommands.items(query: query, chat: chat, actions: actions, prompts: promptLibrary?.snapshot ?? [], models: Self.models,
                                      chats: paletteMode ? paletteChats(except: chat.id) : [], sweeps: host.sweepTemplates)
    slashItems = Dictionary(results.map { ($0.id, $0) }, uniquingKeysWith: { first, _ in first })
    popup.setItems(results.map {
      MentionItem(id: $0.id, group: $0.group, letter: "/", hue: .gray, label: $0.label, detail: $0.detail)
    }, context)
    mentionSlot.setChild(popup, context)
    return true
  }

  /// Takes the saved prompts' library from the session (main actor), then refreshes an open popup.
  private func fetchPromptLibrary() {
    Task { @MainActor [host, weak self] in
      let library = host.session.prompts
      self?.executor?.post { [weak self] in
        guard let self else { return }
        promptLibrary = library
        if slash != nil { updateMention() }
      }
    }
  }

  private func chooseSlash(_ entry: SlashItem) {
    guard let context, let query = slash else { return }
    let chat = store.chat(displayedChat ?? store.selectedChatID)
    let last = chat?.turns.last
    let references = composedMessage().references
    // The "/query" goes first, whatever the entry does.
    composerDocument.replace(0..<(query.utf16.count + 1), with: "", origin: .user)
    closeMention()
    switch entry.kind {
    case .newChat:
      clearNotice()
      store.select(store.newChat())
      setListOpen(false)
    case .mode(let mode):
      guard let chat = displayedChat else { return }
      Task { @MainActor [host] in host.session.setMode(mode, chat: chat) }
    case .model(let model):
      setModel(model)
    case .effort(let effort):
      guard let chat = displayedChat else { return }
      Task { @MainActor [host] in host.session.setEffort(effort, chat: chat) }
    case .verify:
      guard let number = last?.number else { return }
      onMainAsync { session, chat in try await session.verify(chat: chat, turn: number) }
    case .branch:
      guard let number = last?.number else { return }
      onMain { session, chat in _ = try session.branch(chat: chat, turn: number) }
    case .summarize:
      onMainAsync { session, chat in _ = try await session.summarizeAndContinue(chat: chat) }
    case .sweep(let id):
      let title = host.sweepTemplates.first { $0.id == id }?.title ?? id
      Task { @MainActor [host, weak self] in
        do {
          try host.startSweep(template: id)
          self?.executor?.post { [weak self] in
            guard let self, let context = self.context else { return }
            showNotice("Started sweep “\(title)”: it runs in its own chat", action: nil, isError: false, context)
          }
        } catch { self?.post(error) }
      }
    case .fold(let folded):
      onMain { session, chat in
        for turn in session.store.chat(chat)?.turns ?? [] where turn.status.isTerminal {
          session.store.updateTurn(chat, turn: turn.id) { $0.folded = folded }
        }
      }
    case .action(let title):
      chips.removeAll()
      composerDocument.setText("")
      updateSendButton(context)
      host.performAction(title, on: references)
    case .prompt(let prompt):
      insertConverted(prompt.text, context)
      editorController.focus()
    case .chat(let id):
      guard store.chat(id) != nil else { break }
      clearNotice()
      store.select(id)
      setListOpen(false)
    }
    updateSendButton(context)
  }

  private func choose(_ item: MentionItem) {
    if slash != nil {
      if let entry = slashItems[item.id] { chooseSlash(entry) }
      return
    }
    guard let context, let mention, let reference = mentionItems[item.id] else { return }
    editor.select(mention.range)
    closeMention()
    insertChip(reference, label: item.label, context)
  }

  /// Puts a chip for `reference` at the caret, followed by a space.
  private func insertChip(_ reference: AgentReference, label: String? = nil, _ context: UIContext, spaced: Bool = true) {
    let chat = store.chat(displayedChat ?? store.selectedChatID)
    let display = host.display(reference, chat: chat, sentLabel: nil)
    let id = chips.add(reference, label: label ?? display.label, letter: display.letter, hue: display.hue)
    editor.insertAttachment(id)
    if spaced { _ = editor.perform(.insertText(" ")) }
    editorController.focus()
    updateSendButton(context)
  }

  private func removeChip(_ id: TextAttachmentID) {
    guard let mark = composerDocument.attachments.marks.first(where: { $0.payload == id }) else { return }
    composerDocument.replace(mark.range, with: "", origin: .user)
  }

  /// The composer's text with each chip written as a markdown link, and the chips' references.
  public func composedMessage() -> (text: String, references: [AgentReference]) {
    let text = composerDocument.string as NSString
    var result = ""
    var references: [AgentReference] = []
    var cursor = 0
    for mark in composerDocument.attachments.marks.sorted(by: { $0.range.lowerBound < $1.range.lowerBound }) {
      guard mark.range.lowerBound >= cursor, mark.range.upperBound <= text.length,
            let chip = chips.entry(mark.payload) else { continue }
      result += text.substring(with: NSRange(location: cursor, length: mark.range.lowerBound - cursor))
      let label = chip.label.replacingOccurrences(of: "]", with: ")").replacingOccurrences(of: "[", with: "(")
      result += "[\(label)](\(chip.reference.uri))"
      references.append(chip.reference)
      cursor = mark.range.upperBound
    }
    result += text.substring(from: cursor)
    return (result.replacingOccurrences(of: "\u{FFFC}", with: ""), references)
  }

  private func send() {
    guard let context, let chat = displayedChat else { return }
    let (text, references) = composedMessage()
    let images = attachedImages.map(\.data)
    guard !text.trimmingCharacters(in: .whitespacesAndNewlines).isEmpty || !images.isEmpty else { return }
    composerDocument.setText("")
    chips.removeAll()
    attachedImages.removeAll()
    composer.setAttachments([], context)
    closeMention()
    clearNotice()
    updateSendButton(context)
    Task { @MainActor [host, weak self] in
      do { try await host.session.send(.init(text: text, references: references, images: images), chat: chat) }
      catch { self?.post(error) }
    }
  }

  private func stop() {
    Task { @MainActor [host] in host.session.stop() }
  }

  // MARK: - Images

  /// Attaches dropped or pasted images (files of image types, or image data).
  @discardableResult
  private func attach(_ items: [ExternalItem]) -> Bool {
    guard let context else { return false }
    var added = false
    for item in items where attachedImages.count < AgentSession.maxImagesPerMessage {
      let data: Data?
      switch item {
      case .image(let png): data = Self.normalizedPNG(png)
      case .file(let url):
        guard let type = UTType(filenameExtension: url.pathExtension), type.conforms(to: .image) else { continue }
        data = (try? Data(contentsOf: url)).flatMap(Self.normalizedPNG)
      case .text: continue
      }
      guard let data else { continue }
      attachedImages.append((UUID(), data))
      added = true
    }
    if added { updateAttachments(context) }
    return added
  }

  private func updateAttachments(_ context: UIContext) {
    composer.setAttachments(attachedImages.map { image in
      let thumbnail: UIElement = NSImage(data: image.data).map {
        Image(nsImage: $0).resizable().scaledToFit().frame(maxWidth: 64, maxHeight: 44)
      } ?? Text("Image").font(.caption)
      let remove = Button("Remove") { [weak self] in
        guard let self, let context = self.context else { return }
        attachedImages.removeAll { $0.id == image.id }
        updateAttachments(context)
      }.buttonStyle(.borderless).help("Remove this image")
      return VStack(spacing: 2) { thumbnail; remove }
    }, context)
    updateSendButton(context)
  }

  private func chooseImage() {
    DispatchQueue.main.async { [weak self] in
      let panel = NSOpenPanel()
      panel.allowedContentTypes = [.image]
      panel.allowsMultipleSelection = true
      guard let urls = AutomationFileDialogs.runModal(panel) else { return }
      self?.executor?.post { [weak self] in self?.attach(urls.map { .file($0) }) }
    }
  }

  /// PNG, at most 1568 px on the long edge, at most 5 MB.
  public static func normalizedPNG(_ data: Data) -> Data? {
    guard data.count <= 20 * 1_024 * 1_024, let source = CGImageSourceCreateWithData(data as CFData, nil),
          let image = CGImageSourceCreateThumbnailAtIndex(source, 0, [
            kCGImageSourceCreateThumbnailFromImageAlways: true, kCGImageSourceThumbnailMaxPixelSize: 1568,
            kCGImageSourceCreateThumbnailWithTransform: true,
          ] as CFDictionary) else { return nil }
    let output = NSMutableData()
    guard let destination = CGImageDestinationCreateWithData(output, UTType.png.identifier as CFString, 1, nil) else { return nil }
    CGImageDestinationAddImage(destination, image, nil)
    guard CGImageDestinationFinalize(destination), output.length <= 5 * 1_024 * 1_024 else { return nil }
    return output as Data
  }
}

/// The composer's chips: inline attachments of its text editor.
final class ComposerChips: TextAttachmentProvider {
  struct Entry {
    var reference: AgentReference
    var label: String
    var letter: String
    var hue: ThemeHue
  }

  private var entries: [TextAttachmentID: Entry] = [:]
  private var views: [TextAttachmentID: ReferenceChip] = [:]
  private var next = 1
  var onRemove: ((TextAttachmentID) -> Void)?
  var onHover: ((AgentReference?) -> Void)?

  var isEmpty: Bool { entries.isEmpty }

  func add(_ reference: AgentReference, label: String, letter: String, hue: ThemeHue) -> TextAttachmentID {
    let id = TextAttachmentID(next)
    next += 1
    entries[id] = Entry(reference: reference, label: label, letter: letter, hue: hue)
    return id
  }

  func entry(_ id: TextAttachmentID) -> Entry? { entries[id] }

  func removeAll() {
    entries.removeAll()
    views.removeAll()
  }

  func makeElement(for id: TextAttachmentID, source: String?) -> UIElement {
    guard let entry = entries[id] else { return EmptyElement() }
    let chip = ReferenceChip(letter: entry.letter, hue: entry.hue, label: entry.label)
    chip.onHoverChange = { [weak self] hovering in
      self?.onHover?(hovering ? entry.reference : nil)
    }
    views[id] = chip
    return chip
  }

  func size(for id: TextAttachmentID, source: String?, maxWidth: Float) -> float2 {
    guard let entry = entries[id] else { return .zero }
    return ReferenceChip.size(letter: entry.letter, label: entry.label)
  }

  /// Deleted items show struck through in the composer too.
  func refresh(host: any AgentPanelHost, chat: AgentChat?, _ context: UIContext) {
    for (id, view) in views {
      guard let entry = entries[id] else { continue }
      let display = host.display(entry.reference, chat: chat, sentLabel: entry.label)
      switch display.state {
      case .deleted(let note, _): view.setState(.deleted(note: note), context)
      default: view.setState(.normal, context)
      }
    }
  }
}
