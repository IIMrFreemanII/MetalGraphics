import AppKit
import Foundation
import ImageIO
import MetalGraphicsAutomation
import MetalGraphicsLib
import UniformTypeIdentifiers

extension AgentTurn: Identifiable {}

/// The agent chat: a transcript of turns streaming in, and a composer whose references are
/// chips. Runs on its window's thread; anything that drives the agent hops to the main actor
/// (`AgentChatController`), and the transcript follows the chat store's changes.
final class ChatPanel: DocumentPanel, @unchecked Sendable {
  private enum Token { static let store = 1, picking = 2, inbox = 3 }
  fileprivate enum ModelChoice: Hashable { case custom }
  fileprivate static let models: [(id: String, title: String)] = [("", "Default model"), ("sonnet", "Sonnet"), ("opus", "Opus"), ("haiku", "Haiku")]

  private let store: AgentChatStore
  private let controller: @MainActor @Sendable () -> AgentChatController
  private let resolver: AgentReferenceResolver
  private var executor: ThreadExecutor?

  // Header
  private var header: ChatHeader!
  private let listView = ChatListView()
  private let listSlot = SingleChildElement()
  private var listOpen = false
  private let modelPicker = Picker("", selection: "", content: {
    return ChatPanel.models.map { Text($0.title).tag($0.id) as UIElement } + [Text("Custom…").tag(ModelChoice.custom)]
  })
  private let customModel = TextField("Model ID", text: "", prompt: "Model ID")
  private let customSlot = SingleChildElement()
  private let statusText = Text("").font(.caption).foregroundColor(.secondaryLabel).lineLimit(1)
  private let statusSlot = SingleChildElement()
  private var shownStatus = ""
  // Transcript
  private var list: VList<AgentTurn>!
  private var transcript: ScrollView!
  private let emptyState = ChatEmptyState()
  private let emptySlot = SingleChildElement()
  private var showsEmptyState = false
  private var firstObjectName: String?
  private var turnViews: [UUID: ChatTurnView] = [:]
  private var displayedTurns: [AgentTurn] = []
  private var displayedChat: UUID?
  private var displayedRevision = -1
  // Notices
  private let noticeText = Text("").font(.callout).foregroundColor(.destructive)
  private let noticeAction = SingleChildElement()
  private let noticeSlot = SingleChildElement()
  // Composer
  let composerDocument = TextDocument("")
  private(set) var editor: TextEditor!
  private let editorController = EditorController()
  private var composer: ChatComposer!
  private let chips = ComposerChips()
  private var attachedImages: [(id: UUID, data: Data)] = []
  private let modePicker = Picker("", selection: AgentMode.auto, content: {
    return AgentMode.allCases.map { Text($0.title).tag($0) as UIElement }
  })
  private let selectionBar = SelectionBar()
  private var selectedIDs: [UUID] = []
  private var selectedName: String?
  private var pickButton: ToggleChip!
  private let mentionSlot = SingleChildElement()
  private var mention: (range: Range<Int>, query: String)?
  private var mentionDismissedAt: Int?
  private var mentionItems: [String: AgentReference] = [:]
  private var popup: MentionPopup!
  private var running = false

  convenience override init() {
    self.init(store: .shared, controller: { AgentChatController.shared })
  }

  init(store: AgentChatStore, controller: @escaping @MainActor @Sendable () -> AgentChatController,
       document: SceneDocument = .shared, cameras: RendererCameras = .shared) {
    self.store = store
    self.controller = controller
    resolver = AgentReferenceResolver(document: document, cameras: cameras, store: store)
    super.init(document: document)
    let spacing = Theme.current.spacing

    header = ChatHeader(modelPicker: modelPicker, onToggleList: { [weak self] in self?.toggleList() }, onNewChat: { [weak self] in
      guard let self else { return }
      clearNotice()
      store.select(store.newChat())
      setListOpen(false)
    })
    listView.onSelect = { [weak self] id in
      guard let self else { return }
      clearNotice()
      store.select(id)
      setListOpen(false)
    }
    listView.onRename = { [store] id, title in store.rename(id, to: title) }
    listView.onDelete = { [store] id in store.delete(id) }
    emptyState.onChoose = { [weak self] prompt in self?.fillComposer(prompt) }
    selectionBar.onReference = { [weak self] in self?.referenceSelection() }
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
    popup = MentionPopup { [weak self] item in self?.choose(item) }

    modePicker.onSelectionChange = { [weak self] value in
      guard let self, let context, let mode = value.base as? AgentMode, let chat = displayedChat else { return }
      modePicker.setSelection(mode, context)
      Task { @MainActor [controller] in controller().setMode(mode, chat: chat) }
    }
    pickButton = ToggleChip("Pick", isOn: false) { on in AgentPicking.shared.setArmed(on) }
    let attachButton = Button("Image…") { [weak self] in self?.chooseImage() }.buttonStyle(.borderless)
      .help("Attach an image (or paste or drop one)")
    composer = ChatComposer(
      editor: editor.font(.system(size: 13)),
      accessories: [modePicker.help("Ask: approve each change · Auto: changes apply live · Plan: read-only until you run the plan"), pickButton.help("Click an object in a viewport to reference it"), attachButton],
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

    child = VStack(alignment: .leading, spacing: 0) {
      header
      customSlot.padding(Inset(horizontal: spacing.md))
      listSlot
      statusSlot.padding(Inset(horizontal: spacing.md))
      ZStack(alignment: .topLeading) {
        transcript.frame(maxWidth: .infinity, maxHeight: .infinity)
        emptySlot
      }.frame(maxWidth: .infinity, maxHeight: .infinity)
      noticeSlot
      mentionSlot.padding(Inset(horizontal: spacing.sm))
      selectionBar
      composerArea.padding(spacing.sm)
    }
    listSlot.child = EmptyElement()
    statusSlot.child = EmptyElement()
    selectionBar.child = EmptyElement()
    noticeSlot.child = EmptyElement()
    mentionSlot.child = EmptyElement()
    customSlot.child = EmptyElement()
    emptySlot.child = EmptyElement()
  }

  // MARK: - Mounting and observing

  override func mount(_ context: UIContext) {
    super.mount(context)
    executor = ThreadState.current.executor
    store.changes.add(self, token: Token.store)
    AgentPicking.shared.changes.add(self, token: Token.picking)
    AgentComposerInbox.shared.changes.add(self, token: Token.inbox)
  }

  override func onMount(_ context: UIContext) {
    super.onMount(context)
    refreshChat(context)
  }

  override func unmount(_ context: UIContext) {
    store.changes.remove(self)
    AgentPicking.shared.changes.remove(self)
    AgentComposerInbox.shared.changes.remove(self)
    AgentHover.shared.set(nil)
    super.unmount(context)
  }

  override func __modelDidChange(_ token: Int, _ animated: Bool) {
    guard let context else { return }
    switch token {
    case Token.store: refreshChat(context)
    case Token.picking:
      pickButton.setIsOn(AgentPicking.shared.armed, context)
      for reference in AgentPicking.shared.take() { insertChip(reference, context) }
    case Token.inbox:
      for reference in AgentComposerInbox.shared.take() { insertChip(reference, context) }
    default: super.__modelDidChange(token, animated)
    }
  }

  /// The scene changed: chips show current names and deleted items.
  override func refresh(_ state: SceneDocument.State, _ context: UIContext) {
    for view in turnViews.values { view.refreshReferences(context) }
    chips.refresh(resolver: resolver, chat: store.chat(displayedChat ?? store.selectedChatID), context)
    let first = state.scene.objects.first?.name
    if first != firstObjectName {
      firstObjectName = first
      emptyState.setObjectName(first, context)
    }
    updateSelectionBar(state, context)
  }

  /// The selection bar follows the selected objects and their names, and nothing else.
  private func updateSelectionBar(_ state: SceneDocument.State, _ context: UIContext) {
    let ids = state.selectedIDs
    let name = state.selectedObject?.name
    guard ids != selectedIDs || name != selectedName else { return }
    selectedIDs = ids
    selectedName = name
    guard let primary = state.selection, state.selectedObject != nil else {
      selectionBar.setContent(nil, context)
      return
    }
    let display = resolver.display(.object(primary), chat: nil)
    selectionBar.setContent(.init(count: ids.count, letter: display.letter, hue: display.hue, label: display.label), context)
  }

  /// + Reference: chips for every selected object, in selection order.
  func referenceSelection() {
    guard let context else { return }
    for id in selectedIDs { insertChip(.object(id), context) }
  }

  /// A starter prompt: replaces the composer's text, focuses it, sends nothing.
  func fillComposer(_ text: String) {
    guard let context else { return }
    chips.removeAll()
    composerDocument.setText(text)
    editor.select(text.utf16.count..<text.utf16.count)
    editorController.focus()
    updateSendButton(context)
  }

  // MARK: - Chat list

  private func toggleList() { setListOpen(!listOpen) }

  func setListOpen(_ open: Bool) {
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
    if listOpen { listView.update(store.summaries, selected: chat.id, now: Date(), context) }
    let switched = displayedChat != chat.id
    if switched {
      displayedChat = chat.id
      turnViews.removeAll()
      displayedTurns = []
      displayedRevision = -1
      list.setItems([], context)
    }
    modePicker.setSelection(chat.mode, context)
    let modelID = chat.model ?? ""
    if Self.models.contains(where: { $0.id == modelID }) {
      if modelPicker.selection != AnyHashable(ModelChoice.custom) || modelID.isEmpty { modelPicker.setSelection(modelID, context) }
    } else {
      modelPicker.setSelection(ModelChoice.custom, context)
      customModel.setText(modelID, context)
      customSlot.setChild(customModel, context)
    }

    running = chat.runningTurn != nil
    composer.setRunning(running, context)
    updateSendButton(context)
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
    for turn in chat.turns {
      guard let view = turnViews[turn.id] else { continue }
      if turn != previous[turn.id] { view.update(turn, context) } else { view.updateFooter(turn, context) }
    }
    displayedTurns = chat.turns
    if switched || wasAtBottom {
      context.afterLayout { [weak self, weak context] in
        guard let self, let context, self.context === context else { return }
        let bottom = transcript.scrollableSize
        if transcript.offset != bottom { transcript.scrollTo(offset: bottom, context) }
      }
    }
  }

  // MARK: - Actions on turns

  private var turnActions: ChatTurnActions {
    ChatTurnActions(
      openReference: { [weak self] reference, turn in self?.open(reference, from: turn) },
      hoverReference: { reference in
        AgentHover.shared.set(reference.flatMap { $0.kind == .object ? $0.uuid : nil })
      },
      decide: { [controller] id, decision in Task { @MainActor in controller().decide(id, decision) } },
      undo: { [weak self] turn in self?.onMain { controller, chat in try controller.undo(turn: turn.id, chat: chat) } },
      rewind: { [weak self] turn in self?.onMain { controller, chat in try controller.rewind(chat: chat, toBefore: turn.number) } },
      runPlan: { [weak self] turn, block in self?.onMainAsync { controller, chat in try await controller.runPlan(chat: chat, turn: turn.id, block: block) } },
      revert: { [weak self] turn, block in self?.onMain { controller, chat in try controller.revertDiff(chat: chat, turn: turn.id, block: block) } },
      display: { [weak self] reference, sent in
        guard let self else { return AgentReferenceResolver.Display(letter: "?", hue: .gray, label: "?", state: .normal) }
        let chat = store.chat(displayedChat ?? store.selectedChatID)
        let label = sent ?? chat?.turns.lazy.flatMap(\.message.references).first { $0.reference == reference }?.label
        return resolver.display(reference, chat: chat, sentLabel: label)
      },
      fileURL: { [store, weak self] name in store.fileURL(chat: self?.displayedChat ?? store.selectedChatID, name: name) },
      canUndo: { [resolver] turn in
        turn.status.isTerminal && !turn.undone && turn.undoGroup.map(resolver.document.agentGroupIsLatest) == true
      })
  }

  /// Runs `body` on the main actor with the controller and the shown chat; errors become the notice.
  private func onMain(_ body: @escaping @MainActor (AgentChatController, UUID) throws -> Void) {
    guard let chat = displayedChat else { return }
    Task { @MainActor [controller, weak self] in
      do { try body(controller(), chat) } catch { self?.post(error) }
    }
  }

  private func onMainAsync(_ body: @escaping @MainActor (AgentChatController, UUID) async throws -> Void) {
    guard let chat = displayedChat else { return }
    Task { @MainActor [controller, weak self] in
      do { try await body(controller(), chat) } catch { self?.post(error) }
    }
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
    let display = resolver.display(reference, chat: chat)
    if case .deleted(let note, let deletingTurn) = display.state, let deletingTurn {
      showNotice(note + ".", action: ("Rewind to Before Turn \(deletingTurn)", { [weak self] in
        self?.onMain { controller, chat in try controller.rewind(chat: chat, toBefore: deletingTurn) }
      }), context)
      return
    }
    switch reference.kind {
    case .object:
      guard let id = reference.uuid else { return }
      document.select(id)
      Task { @MainActor in
        let viewport = RendererCameras.shared.contextSnapshot["viewportID"]
        _ = try? await RendererCameras.shared.perform("frame", arguments: viewport == .null ? [:] : ["viewportID": viewport])
      }
    case .light:
      DispatchQueue.main.async { RendererDock.show(kind: "inspector", title: "Inspector") }
    case .viewport:
      let id = reference.id
      DispatchQueue.main.async { RendererDock.space.select(panel: id) }
    case .view:
      guard let camera = chat?.turn(reference.turn ?? 0)?.renders.first(where: { $0.index == reference.index })?.camera else { return }
      Task { @MainActor in
        var arguments = camera.object ?? [:]
        let viewport = RendererCameras.shared.contextSnapshot["viewportID"]
        if viewport != .null { arguments["viewportID"] = viewport }
        _ = try? await RendererCameras.shared.perform("set", arguments: .object(arguments))
      }
    case .shader:
      var lines = reference.lines
      if let index = reference.index {
        let error = AgentShaderErrors.shared.errors(reference.id)
        if error.indices.contains(index - 1),
           let match = error[index - 1].firstMatch(of: /line (\d+)/), let line = Int(match.1) { lines = line...line }
      }
      AgentViewers.shared.showShader(reference.id, lines: lines)
    case .render:
      guard let render = chat?.turn(reference.turn ?? 0)?.renders.first(where: { $0.index == reference.index }) else { return }
      AgentViewers.shared.showRender(path: store.fileURL(chat: chat!.id, name: render.image).path,
                                     title: "\(render.title) · \(reference.turn ?? 0).\(render.index)")
    case .image:
      AgentViewers.shared.showRender(path: store.fileURL(chat: chat?.id ?? store.selectedChatID, name: reference.id).path, title: "Image")
    case .turn:
      guard let target = chat?.turn(reference.turn ?? 0), let view = turnViews[target.id] else { return }
      scroll(to: view, context)
    case .tool:
      guard let target = chat?.turn(reference.turn ?? 0), let view = turnViews[target.id] else { return }
      if let card = view.toolCard(reference.id) { card.setIsExpanded(true, context) }
      scroll(to: view, context)
    case .check, .event, .component, .story, .canvas, .arg, .golden, .parity, .source, .board:
      // Not the Renderer's kinds.
      break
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

  private func showNotice(_ message: String, action: (title: String, run: () -> Void)?, _ context: UIContext) {
    noticeText.setText(message, context)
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
    Task { @MainActor [controller] in controller().setModel(model, chat: chat) }
  }

  private func composerChanged() {
    guard let context else { return }
    updateSendButton(context)
    updateMention()
  }

  private func updateSendButton(_ context: UIContext) {
    let hasText = composerDocument.string.contains { !$0.isWhitespace && $0 != "\u{FFFC}" } || !chips.isEmpty
    composer.setCanSend(hasText || !attachedImages.isEmpty, context)
    composer.setNotice(running ? "Messages you send now reach Claude at its next step." : nil, context)
  }

  private func handle(_ command: EditorCommand) -> Bool {
    if mention != nil {
      switch command {
      case .move(.visualLine, let forward, false):
        if let context { popup.moveSelection(by: forward ? 1 : -1, context) }
        return true
      case .insertNewline, .insertTab:
        popup.chooseSelected()
        return true
      case .cancel:
        mentionDismissedAt = mention?.range.lowerBound
        closeMention()
        return true
      default:
        break
      }
    }
    if case .insertNewline = command {
      send()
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
    let results = resolver.mentionItems(query, chat: chat)
    mentionItems = Dictionary(results.map { ($0.item.id, $0.reference) }, uniquingKeysWith: { first, _ in first })
    popup.setItems(results.map(\.item), context)
    mentionSlot.setChild(popup, context)
  }

  private func closeMention() {
    guard mention != nil, let context else { return }
    mention = nil
    mentionSlot.setChild(EmptyElement(), context)
  }

  private func choose(_ item: MentionItem) {
    guard let context, let mention, let reference = mentionItems[item.id] else { return }
    editor.select(mention.range)
    closeMention()
    insertChip(reference, label: item.label, context)
  }

  /// Puts a chip for `reference` at the caret, followed by a space.
  private func insertChip(_ reference: AgentReference, label: String? = nil, _ context: UIContext) {
    let chat = store.chat(displayedChat ?? store.selectedChatID)
    let display = resolver.display(reference, chat: chat)
    let id = chips.add(reference, label: label ?? display.label, letter: display.letter, hue: display.hue)
    editor.insertAttachment(id)
    _ = editor.perform(.insertText(" "))
    editorController.focus()
    updateSendButton(context)
  }

  private func removeChip(_ id: TextAttachmentID) {
    guard let mark = composerDocument.attachments.marks.first(where: { $0.payload == id }) else { return }
    composerDocument.replace(mark.range, with: "", origin: .user)
  }

  /// The composer's text with each chip written as a markdown link, and the chips' references.
  func composedMessage() -> (text: String, references: [AgentReference]) {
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
    Task { @MainActor [controller, weak self] in
      do { try await controller().send(.init(text: text, references: references, images: images), chat: chat) }
      catch { self?.post(error) }
    }
  }

  private func stop() {
    Task { @MainActor [controller] in controller().stop() }
  }

  // MARK: - Images

  /// Attaches dropped or pasted images (files of image types, or image data).
  @discardableResult
  private func attach(_ items: [ExternalItem]) -> Bool {
    guard let context else { return false }
    var added = false
    for item in items where attachedImages.count < AgentChatController.maxImagesPerMessage {
      let data: Data?
      switch item {
      case .image(let png): data = Self.normalizedPNG(png)
      case .file(let url):
        guard let type = UTType(filenameExtension: url.pathExtension), type.conforms(to: .image) else { continue }
        data = (try? Data(contentsOf: url)).flatMap(Self.normalizedPNG)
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
  static func normalizedPNG(_ data: Data) -> Data? {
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
    chip.onHoverChange = { hovering in
      AgentHover.shared.set(hovering && entry.reference.kind == .object ? entry.reference.uuid : nil)
    }
    views[id] = chip
    return chip
  }

  func size(for id: TextAttachmentID, source: String?, maxWidth: Float) -> float2 {
    guard let entry = entries[id] else { return .zero }
    return ReferenceChip.size(letter: entry.letter, label: entry.label)
  }

  /// Deleted items show struck through in the composer too.
  func refresh(resolver: AgentReferenceResolver, chat: AgentChat?, _ context: UIContext) {
    for (id, view) in views {
      guard let entry = entries[id] else { continue }
      let display = resolver.display(entry.reference, chat: chat, sentLabel: entry.label)
      switch display.state {
      case .deleted(let note, _): view.setState(.deleted(note: note), context)
      default: view.setState(.normal, context)
      }
    }
  }
}
