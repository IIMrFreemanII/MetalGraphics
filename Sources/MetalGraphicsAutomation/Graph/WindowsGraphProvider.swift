import AppGraph
import Foundation
import MetalGraphicsLib
import MetalGraphicsAutomationProtocol
import simd

/// The app graph's windows: each window, the labelled elements it shows (as `changes` sees
/// them: visible, with a label or value, nested duplicates dropped), its frame stats since the
/// graph last read them, and the process's CPU. One hop to each window's thread per read; the
/// element tree is walked again only when the window drew since (`automationRevision`).
@MainActor public final class WindowsGraphProvider: AppGraphProvider {
  public let key = "windows"
  /// At most this many elements of one window: actionable first, then those with a value.
  public var elementsPerWindow = 300
  public var elementsInAll = 1_000
  private let app: HeadlessApp?
  private var cache: [String: WindowRead] = [:]
  private var lastRead: TimeInterval?
  private var lastCPU: Double?

  /// `app`: a headless app to read; nil reads the session's or the live windows.
  public init(app: HeadlessApp? = nil) {
    self.app = app
  }

  public func stamp() async -> AppGraphStamp? { nil }

  struct Element: Sendable {
    var id: String
    var type: String
    var label: String
    var value: String?
    var actions: [String]
    var enabled: Bool
    var selected: Bool?
    var panel: String?
  }

  struct WindowRead: Sendable {
    var revision: UInt64
    var scene: String
    var size: SIMD2<Float>
    var idle: Bool
    var paused: Bool
    var stats: AutomationFrameStats.Report?
    var elements: [Element]
    var total: Int
    var focused: String?
    var stale = false
  }

  public func contribute(into builder: inout AppGraphBuilder) async {
    let windows = AutomationGraphWindow.all(app: app)
    let now = ProcessInfo.processInfo.systemUptime
    let seconds = lastRead.map { max(now - $0, 0.001) }
    lastRead = now
    var reads: [(AutomationGraphWindow, WindowRead)] = []
    let limit = elementsPerWindow
    for window in windows {
      let inspector = AutomationInspectors.inspector(window.id)
      let known = cache[window.id]
      let knownRevision = known?.revision
      do {
        var read = try await window.read { renderer -> WindowRead in
          let revision = renderer.automationRevision
          var read = WindowRead(revision: revision, scene: renderer.scene.sceneID, size: renderer.windowSize,
                                idle: !renderer.hasWork, paused: renderer.isPaused,
                                stats: renderer.automationStats?.takeForGraph(), elements: [], total: 0)
          // Nothing drew since: the elements are those already read.
          if revision != knownRevision { Self.readElements(renderer, inspector: inspector, limit: limit, into: &read) }
          return read
        }
        if read.revision == knownRevision, let known {
          read.elements = known.elements
          read.total = known.total
          read.focused = known.focused
        }
        cache[window.id] = read
        reads.append((window, read))
      } catch {
        // Closing or busy: what was read last time, marked stale.
        guard var known else { continue }
        known.stale = true
        known.stats = nil
        reads.append((window, known))
      }
    }
    cache = cache.filter { id, _ in windows.contains { $0.id == id } }
    AutomationInspectors.keep(Set(windows.map(\.id)))

    var budget = elementsInAll
    var lines: [String] = []
    for (window, read) in reads {
      let id = "mg://window/" + window.id
      let name = window.title.isEmpty ? read.scene : window.title
      builder.node(id, kind: "window", label: name, group: "window:" + window.id, attributes: [
        ("scene", read.scene), ("size", "\(Int(read.size.x))x\(Int(read.size.y))"), ("key", window.isKey ? "true" : ""),
        ("stale", read.stale ? "true" : ""),
        ("elements", read.total > read.elements.count ? "\(read.elements.count) of \(read.total)" : "\(read.elements.count)"),
      ], volatile: ["key", "stale", "elements"])

      let shown = read.elements.prefix(budget)
      budget -= shown.count
      for element in shown {
        let elementID = "mg://element/" + element.id
        let group = element.panel.map { "panel:" + $0 } ?? "window:" + window.id
        builder.node(elementID, kind: "element", label: element.label, group: group, attributes: [
          ("type", element.type), ("value", element.value ?? ""), ("actions", element.actions.joined(separator: ",")),
          ("enabled", element.enabled ? "" : "false"), ("selected", element.selected.map { $0 ? "true" : "false" } ?? ""),
          ("focused", read.focused == element.id ? "true" : ""),
        ], volatile: ["value", "focused"])
        if let panel = element.panel {
          let panelID = "mg://panel/" + panel
          // A panel the dock provider does not describe still links its elements to the window.
          if !builder.contains(panelID) {
            builder.node(panelID, kind: "panel", label: panel, group: "panel:" + panel)
            builder.edge(panelID, id, "in")
          }
          builder.edge(elementID, panelID, "in")
        } else {
          builder.edge(elementID, id, "in")
        }
        if read.focused == element.id { builder.edge(id, elementID, "focus") }
      }

      // Frame stats since the graph last read them.
      let perf = "mg://perf/" + window.id
      var attributes: [(String, String)] = [("idle", read.idle ? "true" : "false"), ("paused", read.paused ? "true" : "false")]
      if let stats = read.stats {
        let steady = stats.frames - stats.wakes
        attributes += [("frames", "\(stats.frames)"), ("drawn", "\(stats.drawn)"),
                       ("meanMs", steady > 0 ? Self.format(stats.totalMilliseconds / Double(steady)) : ""),
                       ("maxMs", steady > 0 ? Self.format(stats.maxMilliseconds) : ""), ("slow", stats.slow > 0 ? "\(stats.slow)" : ""),
                       ("wakes", stats.wakes > 0 ? "\(stats.wakes)" : ""), ("over", seconds.map { Self.format($0) + "s" } ?? "")]
      } else {
        attributes.append(("stats", read.stale ? "stale" : "off"))
      }
      builder.node(perf, kind: "perf", label: name + " frames", group: "perf", attributes: attributes,
                   volatile: Set(attributes.map(\.0)))
      builder.edge(perf, id, "measures")
      let frames = read.stats.map { " \($0.frames) frames" } ?? ""
      lines.append("\(name) (\(read.idle ? "idle" : "busy")\(frames)\(read.stale ? ", stale" : ""))")
    }

    let cpu = AutomationHost.processCPUSeconds()
    var processAttributes: [(String, String)] = []
    if let lastCPU, let seconds { processAttributes.append(("cpuPercent", Self.format((cpu - lastCPU) / seconds * 100))) }
    lastCPU = cpu
    builder.node("mg://process", kind: "process", label: ProcessInfo.processInfo.processName, group: "perf",
                 attributes: processAttributes + [("windows", "\(reads.count)")], volatile: ["cpuPercent"])
    for (window, _) in reads { builder.edge("mg://process", "mg://window/" + window.id, "runs") }
    if !lines.isEmpty { builder.summary("windows: " + lines.joined(separator: " · ")) }
  }

  nonisolated static func format(_ value: Double) -> String {
    value >= 10 ? String(Int(value.rounded())) : String(format: "%.1f", value)
  }

  /// The window's labelled elements, actionable ones first when there are too many. On the
  /// window's thread.
  nonisolated private static func readElements(_ renderer: RootViewRenderer, inspector: AutomationInspector, limit: Int,
                                                into read: inout WindowRead) {
    var elements: [Element] = []
    let tree = AutomationTree(renderer)
    switch tree {
    case .retained(let root, let context):
      let snapshot = inspector.snapshot(root: root, context: context, size: renderer.windowSize) { element, id in
        var actions: [String] = []
        if element is FormControl || element is any Hittable || element is HelpElement { actions.append("click") }
        if element is TextField { actions.append("type") }
        if element is ScrollView { actions.append("scroll") }
        var panel: String?
        var current = element.nearestAncestor(UIElement.self)
        while let e = current {
          if let scoped = e as? AutomationPanelScoped { panel = scoped.automationPanelID; break }
          current = e.nearestAncestor(UIElement.self)
        }
        elements.append(Element(id: id, type: AutomationInspector.typeName(element), label: "", value: nil, actions: actions,
                                enabled: true, panel: panel))
      }
      // The snapshot's items hold labels and values; immediate regions add items of their own.
      var known = Set<String>()
      for i in elements.indices {
        known.insert(elements[i].id)
        guard let item = snapshot.items[elements[i].id] else { continue }
        fill(&elements[i], item)
      }
      for id in snapshot.order where !known.contains(id) {
        guard let item = snapshot.items[id] else { continue }
        var element = Element(id: id, type: item.type, label: "", value: nil, actions: [], enabled: true)
        fill(&element, item)
        elements.append(element)
      }
      read.focused = snapshot.focused
    case .items(let items):
      let snapshot = inspector.snapshot(tree, size: renderer.windowSize)
      let actions = Dictionary(items.map { (inspector.itemID($0), $0.actions) }, uniquingKeysWith: { a, _ in a })
      for id in snapshot.order {
        guard let item = snapshot.items[id] else { continue }
        var element = Element(id: id, type: item.type, label: "", value: nil, actions: actions[id] ?? [], enabled: true)
        fill(&element, item)
        elements.append(element)
      }
      read.focused = snapshot.focused
    }
    read.total = elements.count
    if elements.count > limit {
      // Stable: tree order within each rank.
      let ranked = elements.enumerated().sorted { a, b in
        let ra = rank(a.element), rb = rank(b.element)
        return ra != rb ? ra < rb : a.offset < b.offset
      }
      elements = ranked.prefix(limit).sorted { $0.offset < $1.offset }.map(\.element)
    }
    read.elements = elements
  }

  nonisolated private static func rank(_ element: Element) -> Int {
    !element.actions.isEmpty ? 0 : element.value != nil ? 1 : 2
  }

  nonisolated private static func fill(_ element: inout Element, _ item: AutomationSnapshot.Item) {
    element.type = item.type
    element.enabled = item.enabled
    element.selected = item.selected
    switch item.value {
    case .string(let s): element.value = s
    case .number(let n): element.value = format(n)
    case .bool(let b): element.value = b ? "on" : "off"
    default: element.value = nil
    }
    element.label = item.label ?? element.value ?? item.type
  }
}
