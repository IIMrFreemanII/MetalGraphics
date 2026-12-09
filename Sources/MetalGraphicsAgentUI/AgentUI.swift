import Foundation
import MetalGraphicsAgent
import MetalGraphicsLib

extension AgentReferenceKind {
  /// The hue of the kind's chips and badges.
  public var hue: ThemeHue {
    switch self {
    case .object, .component: .blue
    case .light, .golden: .yellow
    case .viewport, .view, .canvas: .teal
    case .shader, .story: .purple
    case .image: .pink
    case .render, .board: .indigo
    case .turn, .event: .gray
    case .tool, .arg: .orange
    case .check: .red
    case .parity: .green
    case .source: .brown
    }
  }
}

/// The retained panels' observers of each chat store: `store.changes.add(element, token:)`
/// as for any model; the store's own `AgentObservers` feeds them.
extension AgentChatStore {
  public var changes: ModelObservers { AgentStoreObservers.observers(of: self) }
}

private enum AgentStoreObservers {
  nonisolated(unsafe) private static var table: [ObjectIdentifier: ModelObservers] = [:]
  private static let lock = NSLock()

  static func observers(of store: AgentChatStore) -> ModelObservers {
    lock.withLock {
      if let existing = table[ObjectIdentifier(store)] { return existing }
      let made = ModelObservers()
      table[ObjectIdentifier(store)] = made
      store.observers.observe { [weak made] in made?.notify() }
      return made
    }
  }
}
