import Foundation
import MetalGraphicsAutomation
import XCTest

/// The sweep of old session folders, over a folder of the test's own: never the real temporary one.
final class SessionFolderTests: XCTestCase {
  private var root: URL!
  private let now = Date()
  private let hour: TimeInterval = 3600

  override func setUpWithError() throws {
    root = FileManager.default.temporaryDirectory.appendingPathComponent("SessionFolderTests-" + UUID().uuidString, isDirectory: true)
    try FileManager.default.createDirectory(at: root, withIntermediateDirectories: true)
  }

  override func tearDownWithError() throws { try FileManager.default.removeItem(at: root) }

  private func age(_ url: URL, hours: Double) throws {
    try FileManager.default.setAttributes([.modificationDate: now.addingTimeInterval(-hours * hour)], ofItemAtPath: url.path)
  }

  /// A folder with a log in it, both last changed `hours` ago.
  private func folder(_ name: String = "MetalGraphicsMCP-" + UUID().uuidString, hours: Double = 10) throws -> URL {
    let folder = root.appendingPathComponent(name, isDirectory: true)
    try FileManager.default.createDirectory(at: folder, withIntermediateDirectories: true)
    let log = folder.appendingPathComponent("app.log")
    try Data("log".utf8).write(to: log)
    try age(log, hours: hours)
    try age(folder, hours: hours)
    return folder
  }

  private func sweep(using: Set<String> = []) -> Int {
    AutomationLauncher.sweep(in: root, olderThan: 6 * hour, now: now, using: using)
  }

  private func exists(_ url: URL) -> Bool { FileManager.default.fileExists(atPath: url.path) }

  func testRemovesOldFoldersAndKeepsYoungOnes() throws {
    let old = try folder(), young = try folder(hours: 1)
    XCTAssertEqual(sweep(), 1)
    XCTAssertFalse(exists(old))
    XCTAssertTrue(exists(young))
  }

  func testAYoungItemKeepsAnOldFolder() throws {
    let used = try folder()
    try age(used.appendingPathComponent("app.log"), hours: 1)
    XCTAssertEqual(sweep(), 0)
    XCTAssertTrue(exists(used))
  }

  func testFoldersInUseStayUnderEitherSpellingOfVar() throws {
    let running = try folder(), holdingState = try folder()
    // The temporary folder is under /var, a link to /private/var.
    func other(_ path: String) -> String { path.hasPrefix("/private/") ? String(path.dropFirst(8)) : "/private" + path }
    XCTAssertTrue(running.path.hasPrefix("/var/") || running.path.hasPrefix("/private/var/"), running.path)
    let state = holdingState.appendingPathComponent("state-1", isDirectory: true)
    try FileManager.default.createDirectory(at: state, withIntermediateDirectories: true)
    try age(state, hours: 10)
    try age(holdingState, hours: 10)
    XCTAssertEqual(sweep(using: [other(running.path), other(state.path), ""]), 0)
    XCTAssertTrue(exists(running))
    XCTAssertTrue(exists(holdingState))
  }

  func testAFolderWithAChatStaysAndOneWithoutGoes() throws {
    let talked = try folder(), silent = try folder()
    for (session, name) in [(talked, "chat.json"), (silent, nil)] {
      let chat = session.appendingPathComponent("chats/App/1", isDirectory: true)
      try FileManager.default.createDirectory(at: chat, withIntermediateDirectories: true)
      if let name { try Data("{}".utf8).write(to: chat.appendingPathComponent(name)) }
      try age(session.appendingPathComponent("chats"), hours: 10)
      try age(session, hours: 10)
    }
    XCTAssertEqual(sweep(), 1)
    XCTAssertTrue(exists(talked))
    XCTAssertFalse(exists(silent))
  }

  func testOtherNamesFilesAndLinksStay() throws {
    let names = ["smoke-" + UUID().uuidString, "MetalGraphicsMCP-notes", "MetalGraphicsMCP-" + UUID().uuidString + "-copy"]
    let others = try names.map { try folder($0) }
    let file = root.appendingPathComponent("MetalGraphicsMCP-" + UUID().uuidString)
    try Data().write(to: file)
    try age(file, hours: 10)
    let target = try folder("target")
    let link = root.appendingPathComponent("MetalGraphicsMCP-" + UUID().uuidString)
    try FileManager.default.createSymbolicLink(at: link, withDestinationURL: target)
    // A later `now` makes even the new link old.
    XCTAssertEqual(AutomationLauncher.sweep(in: root, olderThan: 6 * hour, now: now.addingTimeInterval(24 * hour), using: []), 0)
    for url in others + [file, link, target.appendingPathComponent("app.log")] { XCTAssertTrue(exists(url), url.lastPathComponent) }
  }

  func testAMissingDirectoryRemovesNothing() {
    XCTAssertEqual(AutomationLauncher.sweep(in: root.appendingPathComponent("none"), olderThan: 0, now: now, using: []), 0)
  }
}
