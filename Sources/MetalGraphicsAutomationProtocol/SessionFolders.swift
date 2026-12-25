import Foundation

/// The temporary folders of launched sessions (log, chats, saved states) are kept for inspection
/// after a session ends; old ones are removed here, or they fill the disk.
extension AutomationLauncher {
  package static let sessionFolderPrefix = "MetalGraphicsMCP-"
  /// How long a session's folder is left after the last change in it.
  package static let sessionFolderAge: TimeInterval = 6 * 60 * 60

  /// Removes the session folders in `directory` that nothing changed for `age`: the newest of the
  /// folder and what is directly in it counts. A folder that is, or holds, a path in `using` stays.
  /// So does one with a chat in it: somebody's words, and small. Only real folders named
  /// `MetalGraphicsMCP-<UUID>` are touched. Returns how many went.
  @discardableResult
  package static func sweep(in directory: URL, olderThan age: TimeInterval, now: Date, using: Set<String>) -> Int {
    let files = FileManager.default
    guard let names = try? files.contentsOfDirectory(atPath: directory.path) else { return 0 }
    // /var and /private/var are one place.
    func resolved(_ path: String) -> String { URL(fileURLWithPath: path).resolvingSymlinksInPath().path }
    let kept = using.filter { !$0.isEmpty }.map(resolved)
    var removed = 0
    for name in names where name.hasPrefix(sessionFolderPrefix) {
      let id = String(name.dropFirst(sessionFolderPrefix.count))
      guard id.count == 36, UUID(uuidString: id) != nil else { continue }
      let folder = directory.appendingPathComponent(name)
      // `attributesOfItem` does not follow a link.
      guard let attributes = try? files.attributesOfItem(atPath: folder.path),
            attributes[.type] as? FileAttributeType == .typeDirectory,
            var newest = attributes[.modificationDate] as? Date,
            let items = try? files.contentsOfDirectory(atPath: folder.path) else { continue }
      for item in items {
        let date = (try? files.attributesOfItem(atPath: folder.appendingPathComponent(item).path))?[.modificationDate] as? Date
        // An item that cannot be read may be new: keep the folder.
        newest = max(newest, date ?? now)
      }
      guard now.timeIntervalSince(newest) > age else { continue }
      let path = resolved(folder.path)
      guard !kept.contains(where: { $0 == path || $0.hasPrefix(path + "/") }) else { continue }
      if holdsFiles(folder.appendingPathComponent("chats")) { continue }
      if (try? files.removeItem(at: folder)) != nil { removed += 1 }
    }
    return removed
  }

  private static func holdsFiles(_ folder: URL) -> Bool {
    guard let items = FileManager.default.enumerator(at: folder, includingPropertiesForKeys: [.isRegularFileKey]) else { return false }
    for case let item as URL in items where (try? item.resourceValues(forKeys: [.isRegularFileKey]))?.isRegularFile == true { return true }
    return false
  }

  /// The launcher's own sweep of the temporary folder, in the background so a launch does not
  /// wait. Running sessions keep their folders, and so does the one holding `state`.
  static func sweepSessionFolders(state: String?) {
    DispatchQueue.global(qos: .utility).async {
      var using = Set(AutomationDiscovery.sessions().compactMap { $0["directory"].string })
      if let state { using.insert(state) }
      sweep(in: FileManager.default.temporaryDirectory, olderThan: sessionFolderAge, now: Date(), using: using)
    }
  }
}
