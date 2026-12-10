import Foundation
import MetalGraphicsAutomationProtocol

/// Every chat, the selected one, and their files. Read from any window thread; written by the
/// agent session on the main actor and by panels. Observers hear about each change on their own
/// window's thread (`MetalGraphicsAgentUI` bridges `observers` to `ModelObservers`), one delivery per
/// burst of writes.
///
/// Each chat is a folder: `chat.json` and its images (renders, pasted images, checkpoints).
/// Saving is debounced on a background queue; a turn's end flushes.
public final class AgentChatStore: @unchecked Sendable {
  public struct ChatSummary: Equatable, Sendable {
    public let id: UUID
    /// The shown title: the custom one, else the first message's.
    public let title: String
    public let running: Bool
    /// When the chat last changed.
    public var updated = Date.distantPast

    public init(id: UUID, title: String, running: Bool, updated: Date = .distantPast) {
      self.id = id
      self.title = title
      self.running = running
      self.updated = updated
    }
  }

  public static let maxChats = 50
  public static let maxTurnsPerChat = 200

  /// The folder of this app's chats under Application Support/MetalGraphics. Set before `shared`
  /// is first read (the Renderer's are in "Chats").
  nonisolated(unsafe) public static var appFolder = "Chats"

  public static let shared = AgentChatStore(directory: defaultDirectory(environment: ProcessInfo.processInfo.environment))

  /// Hears every change (`MetalGraphicsAgentUI` turns it into the panel's `ModelObservers`).
  public let observers = AgentObservers()
  /// The folder of chat folders. A temporary one when the app runs headless or under tests.
  public let directory: URL
  private let removesDirectoryOnDeinit: Bool
  private let lock = NSLock()
  private var chats: [AgentChat] = []
  private var selectedID: UUID
  private var dirty: Set<UUID> = []
  private var saveScheduled = false
  private var error: String?
  private let io = DispatchQueue(label: "MetalGraphics.AgentChatStore", qos: .utility)

  public init(directory: URL?) {
    if let directory {
      self.directory = directory
      removesDirectoryOnDeinit = false
    } else {
      self.directory = FileManager.default.temporaryDirectory
        .appendingPathComponent("MetalGraphics-Chats-\(ProcessInfo.processInfo.processIdentifier)-\(UUID().uuidString.prefix(8))", isDirectory: true)
      removesDirectoryOnDeinit = true
    }
    try? FileManager.default.createDirectory(at: self.directory, withIntermediateDirectories: true,
                                             attributes: [.posixPermissions: 0o700])
    var loaded: [AgentChat] = []
    var loadError: String?
    let decoder = JSONDecoder()
    decoder.dateDecodingStrategy = .iso8601
    if let folders = try? FileManager.default.contentsOfDirectory(at: self.directory, includingPropertiesForKeys: nil) {
      for folder in folders where UUID(uuidString: folder.lastPathComponent) != nil {
        let file = folder.appendingPathComponent("chat.json")
        guard FileManager.default.fileExists(atPath: file.path) else { continue }
        do {
          var chat = try decoder.decode(AgentChat.self, from: Data(contentsOf: file))
          // Work in flight when the app closed is not resumed.
          for index in chat.turns.indices where chat.turns[index].status == .running {
            chat.turns[index].status = .failed
            chat.turns[index].finished = chat.turns[index].finished ?? Date()
            chat.turns[index].blocks.append(AgentBlockEntry(block: .notice("The app closed before this turn finished.", isError: true)))
          }
          // Approvals and undo do not survive a restart.
          for index in chat.turns.indices {
            chat.turns[index].undoGroup = nil
            for block in chat.turns[index].blocks.indices {
              if case .approval(var approval) = chat.turns[index].blocks[block].block, approval.decision == nil {
                approval.decision = .deny
                chat.turns[index].blocks[block].block = .approval(approval)
              }
              if case .tool(var tool) = chat.turns[index].blocks[block].block, tool.status == .running || tool.status == .waiting {
                tool.status = .cancelled
                chat.turns[index].blocks[block].block = .tool(tool)
              }
            }
          }
          loaded.append(chat)
        } catch {
          loadError = "Could not load a saved chat: \(error.localizedDescription)"
        }
      }
    }
    loaded.sort { $0.updated < $1.updated }
    if loaded.isEmpty { loaded.append(AgentChat()) }
    chats = loaded
    selectedID = loaded.last!.id
    self.error = loadError
  }

  deinit {
    guard removesDirectoryOnDeinit else { return }
    let directory = directory
    io.async { try? FileManager.default.removeItem(at: directory) }
  }

  public static func defaultDirectory(environment: [String: String]) -> URL? {
    if let directory = environment["METALGRAPHICS_CHAT_DIRECTORY"], !directory.isEmpty {
      return URL(fileURLWithPath: directory, isDirectory: true)
    }
    if isTestProcess(environment: environment) { return nil }
    if environment["METALGRAPHICS_AUTOMATION_MODE"] == "headless" { return nil }
    return FileManager.default.urls(for: .applicationSupportDirectory, in: .userDomainMask).first?
      .appendingPathComponent("MetalGraphics/" + appFolder, isDirectory: true)
  }

  /// Whether this process runs tests: Xcode's runner, or `swift test`'s (`xctest`, and
  /// `swiftpm-testing-helper` for swift-testing), where none of the others hold. Tests never see
  /// or write the user's chats.
  static func isTestProcess(environment: [String: String]) -> Bool {
    let name = ProcessInfo.processInfo.processName
    return name.hasSuffix("Tests") || name == "xctest" || name == "swiftpm-testing-helper" ||
      environment["XCTestConfigurationFilePath"] != nil || environment["XCTestBundlePath"] != nil ||
      Bundle.main.bundleURL.pathExtension == "xctest" || NSClassFromString("XCTestCase") != nil
  }

  // MARK: - Reading

  public var selectedChatID: UUID { lock.withLock { selectedID } }
  public var selectedChat: AgentChat { lock.withLock { chats.first { $0.id == selectedID } ?? chats[chats.count - 1] } }
  public var persistenceError: String? { lock.withLock { error } }

  /// The running turn's status line ("Requesting…", "Waiting for your approval"), not saved.
  public var status: String? { lock.withLock { liveStatus } }
  private var liveStatus: String?

  public func setStatus(_ status: String?) {
    let changed = lock.withLock { () -> Bool in
      guard liveStatus != status else { return false }
      liveStatus = status
      return true
    }
    if changed { observers.notify() }
  }

  /// Newest first.
  public var summaries: [ChatSummary] {
    lock.withLock {
      chats.reversed().filter { !$0.isInline }.map { ChatSummary(id: $0.id, title: $0.displayTitle, running: $0.runningTurn != nil, updated: $0.updated) }
    }
  }

  public func chat(_ id: UUID) -> AgentChat? { lock.withLock { chats.first { $0.id == id } } }

  /// A chat's searchable text, folded, as of a revision and title.
  private struct SearchEntry {
    var revision: Int
    var title: String
    var text: String
  }
  private var searchIndex: [UUID: SearchEntry] = [:]

  /// The chats whose title or any turn's text contains `query`, ignoring case and diacritics.
  /// Reads the chats the store holds in memory (it loads all of them at start); each chat's folded
  /// text is cached and rebuilt only when its revision or title changed, so a keystroke costs one
  /// `contains` per chat. Safe from any thread.
  public func chatIDs(matching query: String) -> Set<UUID> {
    let needle = AgentChatSearch.folded(query.trimmingCharacters(in: .whitespacesAndNewlines))
    guard !needle.isEmpty else { return [] }
    let (stale, live): ([AgentChat], Set<UUID>) = lock.withLock {
      let live = Set(chats.map(\.id))
      for id in searchIndex.keys where !live.contains(id) { searchIndex[id] = nil }
      return (chats.filter { chat in
        guard !chat.isInline, let entry = searchIndex[chat.id] else { return !chat.isInline }
        return entry.revision != chat.revision || entry.title != chat.displayTitle
      }, live)
    }
    // Built outside the lock: a chat is a value, and a writer must not wait on a long chat.
    let built = stale.map { chat in
      (chat.id, SearchEntry(revision: chat.revision, title: chat.displayTitle,
                            text: AgentChatSearch.folded(chat.turns.map(AgentChatSearch.text(of:)).joined(separator: "\n"))))
    }
    return lock.withLock {
      for (id, entry) in built where live.contains(id) { searchIndex[id] = entry }
      var found: Set<UUID> = []
      for (id, entry) in searchIndex where live.contains(id) {
        if AgentChatSearch.folded(entry.title).contains(needle) || entry.text.contains(needle) { found.insert(id) }
      }
      return found
    }
  }

  /// The chat with a turn running, if any (one at a time across chats).
  public var runningChatID: UUID? { lock.withLock { chats.first { $0.runningTurn != nil }?.id } }

  // MARK: - Writing

  /// A hidden chat for one inline edit: not selected, not listed.
  public func newInlineChat(model: String? = nil) -> UUID {
    let id: UUID = lock.withLock {
      var chat = AgentChat()
      chat.inline = true
      chat.mode = .auto
      let selected = chats.first { $0.id == selectedID }
      chat.model = model ?? selected?.model
      chat.effort = selected?.effort
      chats.insert(chat, at: 0)
      dirty.insert(chat.id)
      return chat.id
    }
    scheduleSave()
    observers.notify()
    return id
  }

  @discardableResult
  public func newChat(mode: AgentMode? = nil, model: String? = nil) -> UUID {
    let id: UUID = lock.withLock {
      // Reuse an untouched chat rather than piling up empty ones.
      if let current = chats.first(where: { $0.id == selectedID }), current.turns.isEmpty {
        return current.id
      }
      var chat = AgentChat()
      let previous = chats.first { $0.id == selectedID }
      chat.mode = mode ?? previous?.mode ?? .auto
      chat.model = model ?? previous?.model
      chat.effort = previous?.effort
      chats.append(chat)
      selectedID = chat.id
      dirty.insert(chat.id)
      trimLocked()
      return chat.id
    }
    scheduleSave()
    observers.notify()
    return id
  }

  public func select(_ id: UUID) {
    let changed = lock.withLock {
      guard selectedID != id, chats.contains(where: { $0.id == id }) else { return false }
      selectedID = id
      return true
    }
    if changed { observers.notify() }
  }

  /// Names a chat (`nil` or blank goes back to its first message's title). Saves soon and
  /// notifies; the chat's last-change time and revision stay.
  public func rename(_ id: UUID, to title: String?) {
    let trimmed = title?.trimmingCharacters(in: .whitespacesAndNewlines)
    let changed = lock.withLock { () -> Bool in
      guard let index = chats.firstIndex(where: { $0.id == id }) else { return false }
      let value = trimmed?.isEmpty == false ? trimmed : nil
      guard chats[index].customTitle != value else { return false }
      chats[index].customTitle = value
      dirty.insert(id)
      return true
    }
    guard changed else { return }
    scheduleSave()
    observers.notify()
  }

  /// Applies `body` to the chat, bumps its revision, saves soon and notifies observers.
  @discardableResult
  public func update<T>(_ id: UUID, _ body: (inout AgentChat) throws -> T) rethrows -> T? {
    let result: T? = try lock.withLock {
      guard let index = chats.firstIndex(where: { $0.id == id }) else { return nil }
      let value = try body(&chats[index])
      chats[index].revision += 1
      chats[index].updated = Date()
      dirty.insert(id)
      return value
    }
    guard result != nil else { return nil }
    scheduleSave()
    observers.notify()
    return result
  }

  /// Applies `body` to one turn of a chat.
  @discardableResult
  public func updateTurn<T>(_ chatID: UUID, turn turnID: UUID, _ body: (inout AgentTurn) throws -> T) rethrows -> T? {
    try update(chatID) { chat -> T? in
      guard let index = chat.turns.firstIndex(where: { $0.id == turnID }) else { return nil }
      return try body(&chat.turns[index])
    } ?? nil
  }

  public func delete(_ id: UUID) {
    let folder = chatFolder(id)
    lock.withLock {
      chats.removeAll { $0.id == id }
      if chats.isEmpty { chats.append(AgentChat()) }
      if !chats.contains(where: { $0.id == selectedID }) { selectedID = chats[chats.count - 1].id }
    }
    io.async { try? FileManager.default.removeItem(at: folder) }
    observers.notify()
  }

  private func trimLocked() {
    while chats.count > Self.maxChats,
          let oldest = chats.firstIndex(where: { $0.id != selectedID && $0.runningTurn == nil }) {
      let removed = chats.remove(at: oldest)
      let folder = chatFolder(removed.id)
      io.async { try? FileManager.default.removeItem(at: folder) }
    }
  }

  // MARK: - Files

  public func chatFolder(_ id: UUID) -> URL { directory.appendingPathComponent(id.uuidString, isDirectory: true) }

  public func fileURL(chat id: UUID, name: String) -> URL {
    chatFolder(id).appendingPathComponent((name as NSString).lastPathComponent)
  }

  /// Writes `data` beside the chat and returns its name.
  public func writeFile(chat id: UUID, data: Data, extension pathExtension: String = "png") throws -> String {
    let name = UUID().uuidString.lowercased() + "." + pathExtension
    let folder = chatFolder(id)
    try FileManager.default.createDirectory(at: folder, withIntermediateDirectories: true, attributes: [.posixPermissions: 0o700])
    try data.write(to: folder.appendingPathComponent(name), options: .atomic)
    return name
  }

  /// Copies the files of one chat's folder (renders, images) into another's, but not `chat.json`
  /// or any subfolder. Pending saves are written first, so the source folder exists.
  public func copyFiles(from source: UUID, to target: UUID) {
    flush()
    let manager = FileManager.default
    guard let names = try? manager.contentsOfDirectory(atPath: chatFolder(source).path) else { return }
    let destination = chatFolder(target)
    try? manager.createDirectory(at: destination, withIntermediateDirectories: true, attributes: [.posixPermissions: 0o700])
    for name in names where name != "chat.json" {
      let from = chatFolder(source).appendingPathComponent(name)
      var isFolder: ObjCBool = false
      guard manager.fileExists(atPath: from.path, isDirectory: &isFolder), !isFolder.boolValue else { continue }
      try? manager.copyItem(at: from, to: destination.appendingPathComponent(name))
    }
  }

  public func readFile(chat id: UUID, name: String) -> Data? {
    try? Data(contentsOf: fileURL(chat: id, name: name))
  }

  // MARK: - Saving

  private func scheduleSave() {
    let schedule = lock.withLock { () -> Bool in
      guard !saveScheduled else { return false }
      saveScheduled = true
      return true
    }
    guard schedule else { return }
    io.asyncAfter(deadline: .now() + 0.5) { [weak self] in self?.save() }
  }

  /// Writes every changed chat now, on the calling thread.
  public func flush() {
    io.sync { save() }
  }

  private func save() {
    let pending: [AgentChat] = lock.withLock {
      saveScheduled = false
      let ids = dirty
      dirty.removeAll()
      return chats.filter { ids.contains($0.id) && !$0.turns.isEmpty }
    }
    var failure: String?
    let encoder = JSONEncoder()
    encoder.outputFormatting = [.sortedKeys]
    encoder.dateEncodingStrategy = .iso8601
    for chat in pending {
      do {
        let folder = chatFolder(chat.id)
        try FileManager.default.createDirectory(at: folder, withIntermediateDirectories: true, attributes: [.posixPermissions: 0o700])
        try encoder.encode(chat).write(to: folder.appendingPathComponent("chat.json"), options: .atomic)
      } catch {
        failure = "Could not save the chat: \(error.localizedDescription)"
      }
    }
    let changed = lock.withLock { () -> Bool in
      guard error != failure else { return false }
      error = failure
      return true
    }
    if changed { observers.notify() }
  }
}


/// Change handlers of a model that is not a UI type. Each `notify` calls every handler on the
/// writer's thread; a UI bridges it to its own observers.
public final class AgentObservers: @unchecked Sendable {
  private let lock = NSLock()
  private var handlers: [UUID: @Sendable () -> Void] = [:]

  public init() {}

  @discardableResult
  public func observe(_ handler: @escaping @Sendable () -> Void) -> UUID {
    let id = UUID()
    lock.withLock { handlers[id] = handler }
    return id
  }

  public func remove(_ id: UUID) {
    _ = lock.withLock { handlers.removeValue(forKey: id) }
  }

  public func notify() {
    for handler in lock.withLock({ Array(handlers.values) }) { handler() }
  }
}
