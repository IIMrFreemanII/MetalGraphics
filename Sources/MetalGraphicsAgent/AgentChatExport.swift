import Foundation

/// A chat as a Markdown file: the messages, replies, tool lines, diffs and checks of the turns
/// that count, with renders and images in a folder beside it.
public enum AgentChatExport {
  /// The Markdown. `imagePath` turns a file name in the chat's folder into the path to link
  /// (nil: leave the image out).
  public static func markdown(_ chat: AgentChat, imagePath: (String) -> String?) -> String {
    var out = ["# " + chat.displayTitle]
    for turn in chat.turns where !turn.rewound {
      out.append("## Turn \(turn.number)")
      out.append("**You:** " + turn.message.text)
      var lastWasList = false
      func paragraph(_ text: String) {
        out.append(text)
        lastWasList = false
      }
      func listLine(_ line: String) {
        if lastWasList, let last = out.popLast() { out.append(last + "\n" + line) } else { out.append(line) }
        lastWasList = true
      }
      for entry in turn.blocks {
        switch entry.block {
        case .text(let text):
          paragraph(text)
        case .tool(let tool):
          listLine("- `\(tool.name)`: \(tool.summary) (\(tool.status.rawValue))")
        case .diff(let diff):
          paragraph("```diff\n" + unifiedLines(diff) + "\n```")
        case .render(let render):
          if let path = imagePath(render.image) { paragraph("![\(render.title)](\(path))") }
        case .check(let check):
          for name in check.images {
            if let path = imagePath(name) { paragraph("![\(check.title)](\(path))") }
          }
          listLine("- Check \(check.title): \(check.passed ? "passed" : "failed")")
        default:
          break
        }
      }
      if let summary = turn.summary, !summary.files.isEmpty || !summary.checks.isEmpty {
        var lines = ["**Summary:**"]
        for file in summary.files {
          lines.append("- `\(file.path)` (\(file.created ? "created, " : "")+\(file.added) -\(file.removed))")
        }
        for check in summary.checks {
          let result = check.passed.map { $0 ? "passed" : "failed" } ?? "looked at"
          lines.append("- Check \(check.title): \(result)")
        }
        paragraph(lines.joined(separator: "\n"))
      }
    }
    return out.joined(separator: "\n\n") + "\n"
  }

  /// `--- file`, `+++ file`, then the lines between the common start and end of the two texts.
  static func unifiedLines(_ diff: AgentDiffRecord) -> String {
    let old = diff.oldText.isEmpty ? [] : diff.oldText.components(separatedBy: "\n")
    let new = diff.newText.isEmpty ? [] : diff.newText.components(separatedBy: "\n")
    var start = 0
    while start < old.count, start < new.count, old[start] == new[start] { start += 1 }
    var oldEnd = old.count
    var newEnd = new.count
    while oldEnd > start, newEnd > start, old[oldEnd - 1] == new[newEnd - 1] {
      oldEnd -= 1
      newEnd -= 1
    }
    return (["--- " + diff.file, "+++ " + diff.file] + old[start..<oldEnd].map { "-" + $0 } + new[start..<newEnd].map { "+" + $0 })
      .joined(separator: "\n")
  }

  /// Writes the chat to `url` (`.md` is added when it has no extension) and copies the renders
  /// and images it links into `<name> files/` beside it. Returns the Markdown file's URL.
  @discardableResult
  public static func write(_ chat: AgentChat, store: AgentChatStore, to url: URL) throws -> URL {
    let file = url.pathExtension.isEmpty ? url.appendingPathExtension("md") : url
    let manager = FileManager.default
    let parent = file.deletingLastPathComponent()
    let folderName = file.deletingPathExtension().lastPathComponent + " files"
    let folder = parent.appendingPathComponent(folderName, isDirectory: true)
    var copied: [String] = []
    let text = markdown(chat) { name in
      let source = store.fileURL(chat: chat.id, name: name)
      guard manager.fileExists(atPath: source.path) else { return nil }
      let base = source.lastPathComponent
      if !copied.contains(base) { copied.append(base) }
      let encoded = { (part: String) in part.addingPercentEncoding(withAllowedCharacters: .urlPathAllowed) ?? part }
      return encoded(folderName) + "/" + encoded(base)
    }
    try manager.createDirectory(at: parent, withIntermediateDirectories: true)
    if !copied.isEmpty {
      try manager.createDirectory(at: folder, withIntermediateDirectories: true)
      for name in copied {
        let target = folder.appendingPathComponent(name)
        if manager.fileExists(atPath: target.path) { try manager.removeItem(at: target) }
        try manager.copyItem(at: store.fileURL(chat: chat.id, name: name), to: target)
      }
    }
    try Data(text.utf8).write(to: file, options: .atomic)
    return file
  }
}
