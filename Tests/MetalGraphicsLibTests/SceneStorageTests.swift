@testable import MetalGraphicsLib
@testable import MetalGraphicsCore
import XCTest

private enum Tab: String {
  case home, text, windows
}

private struct Stored: RawRepresentable {
  var rawValue: String
}

@MainActor
final class SceneStorageTests: XCTestCase {
  private var saved: UserDefaults!

  override func setUp() {
    super.setUp()
    self.saved = UIStorage.defaults
    UIStorage.defaults = UserDefaults(suiteName: "SceneStorageTests.\(UUID().uuidString)")!
  }

  override func tearDown() {
    UIStorage.defaults = self.saved
    super.tearDown()
  }

  func testFallsBackToLastUsedThenDefault() {
    let storage = UISceneStorage()
    XCTAssertEqual(storage.value("tab", default: Tab.home), .home)

    UIStorage.set(Tab.text, for: "tab")
    XCTAssertEqual(storage.value("tab", default: Tab.home), .text)

    storage.set(Tab.windows, for: "tab")
    UIStorage.set(Tab.text, for: "tab")
    XCTAssertEqual(storage.value("tab", default: Tab.home), .windows)
  }

  /// The main thread (a command) and a window's thread (a panel saving its settings) set values
  /// at the same moment: the Storybook crashed live on this.
  func testSetFromSeveralThreadsAtOnce() {
    let persisted = Persisted()
    let lock = NSLock()
    let storage = UISceneStorage(persist: { encoded in lock.withLock { persisted.values.append(encoded) } }, sharesLastUsed: false)
    DispatchQueue.concurrentPerform(iterations: 8) { thread in
      for index in 0 ..< 500 {
        storage.set(Stored(rawValue: "\(index)"), for: "key\(thread).\(index % 20)")
        _ = storage.value("key\((thread + 1) % 8).\(index % 20)", default: Stored(rawValue: ""))
        _ = storage.encoded
      }
    }
    for thread in 0 ..< 8 {
      for slot in 0 ..< 20 {
        XCTAssertEqual(storage.value("key\(thread).\(slot)", default: Stored(rawValue: "")).rawValue, "\(480 + slot)")
      }
    }
    // The last save holds every value: saves reach the host in the order they were made.
    XCTAssertEqual(UISceneStorage(restoring: persisted.values.last ?? "", sharesLastUsed: false).encoded, storage.encoded)
  }

  func testSetWritesBothLevelsAndPersistsOnlyChanges() {
    let persisted = Persisted()
    let storage = UISceneStorage { persisted.values.append($0) }

    storage.set(Tab.text, for: "tab")
    storage.set(Tab.text, for: "tab")

    XCTAssertEqual(UIStorage.value("tab", default: Tab.home), .text)
    XCTAssertEqual(persisted.values, [#"{"tab":"text"}"#])
  }

  /// While the first tree is built, a set keeps its value without persisting it.
  func testHeldChangesAreKeptButNotPersisted() {
    let persisted = Persisted()
    let storage = UISceneStorage { persisted.values.append($0) }
    storage.holdsChanges = true
    storage.set(Tab.text, for: "tab")
    storage.holdsChanges = false

    XCTAssertEqual(storage.value("tab", default: Tab.home), .text)
    XCTAssertEqual(persisted.values, [])
  }

  func testRestoresWhatItPersisted() {
    let first = UISceneStorage()
    first.set(Tab.windows, for: "tab")
    UIStorage.set(Tab.home, for: "tab")

    let restored = UISceneStorage(restoring: first.encoded)
    XCTAssertEqual(restored.value("tab", default: Tab.text), .windows)
  }

  func testWindowsKeepTheirOwnValues() {
    let a = UISceneStorage()
    let b = UISceneStorage()
    a.set(Tab.text, for: "tab")
    b.set(Tab.windows, for: "tab")

    XCTAssertEqual(a.value("tab", default: Tab.home), .text)
    XCTAssertEqual(b.value("tab", default: Tab.home), .windows)
  }

  func testLateRestoreReplacesValuesWithoutPersisting() {
    let persisted = Persisted()
    let storage = UISceneStorage { persisted.values.append($0) }
    storage.restore(from: #"{"tab":"windows"}"#)

    XCTAssertEqual(storage.value("tab", default: Tab.home), .windows)
    XCTAssertEqual(persisted.values, [])
  }
}

/// What a storage handed to `persist`, which is called on the window's thread.
private final class Persisted: @unchecked Sendable {
  var values: [String] = []
}
