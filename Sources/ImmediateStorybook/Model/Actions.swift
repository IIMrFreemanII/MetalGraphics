import Foundation

/// One callback a story made, as the Actions panel lists it.
struct ActionEntry {
  var id: Int
  var time: String
  var name: String
  var value: String
}

/// The Actions panel's log: a ring of the newest `capacity` entries, allocated once. An entry's
/// strings are made when it is logged, on a story's callback or an arg's write-back, never per
/// frame; the panel copies their bytes into the frame's arena. Touched only under `Store.state`.
final class ActionLog: @unchecked Sendable {
  static let capacity = 200

  private var ring = [ActionEntry](repeating: ActionEntry(id: 0, time: "", name: "", value: ""), count: ActionLog.capacity)
  /// Where the next entry goes.
  private var head = 0
  private(set) var count = 0
  private var nextID = 0
  /// Moves on with every change, so the panel can tell it is current.
  private(set) var revision = 0

  private static let clock: DateFormatter = {
    let formatter = DateFormatter()
    formatter.dateFormat = "HH:mm:ss"
    return formatter
  }()

  func append(_ name: String, _ value: String = "") {
    self.ring[self.head] = ActionEntry(id: self.nextID, time: Self.clock.string(from: Date()), name: name, value: value)
    self.nextID += 1
    self.head = (self.head + 1) % Self.capacity
    self.count = min(self.count + 1, Self.capacity)
    self.revision += 1
  }

  func clear() {
    self.head = 0
    self.count = 0
    self.revision += 1
  }

  /// Entry `i`, the newest being 0.
  subscript(newestFirst i: Int) -> ActionEntry {
    self.ring[(self.head - 1 - i + 2 * Self.capacity) % Self.capacity]
  }

  /// The newest entry's name, if any.
  var newestName: String? { self.count > 0 ? self[newestFirst: 0].name : nil }
}
