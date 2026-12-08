import MetalGraphicsCore
import simd

/// One node of an immediate window as automation sees it: a control, a text, a group with a label.
public struct ImmediateNode: Sendable, Equatable {
  /// Its index in last frame's columns: valid until the next frame.
  public let index: Int
  /// Its widget id, or 0 for a node with none (a plain text).
  public let id: UInt64
  public let role: AutomationRole
  /// What it is found by: a control's label, a text's string, a `.help`.
  public let label: String
  /// x, y, width, height, window points, y down.
  public let rect: float4
  /// The part of `rect` its clips leave visible.
  public let visibleRect: float4
  /// A slider's or toggle's value; nil for none.
  public let value: Float?
  public let enabled: Bool
  public let selected: Bool
  /// Its parent's index, -1 for the root.
  public let parent: Int
  /// A text field's text; nil for anything else.
  public let text: String?

  /// Whether any of it is on screen.
  public var isVisible: Bool { self.visibleRect.z > 0 && self.visibleRect.w > 0 }
  /// The middle of its visible part: where a tap lands.
  public var center: float2 {
    float2(self.visibleRect.x + self.visibleRect.z * 0.5, self.visibleRect.y + self.visibleRect.w * 0.5)
  }
}

extension ImmediateContext {
  /// Every labelled node of the last frame, in paint order: controls by their labels, texts by
  /// their strings. Built on demand from the columns (it allocates, so only automation and tests
  /// call it), between frames, on the window's thread.
  public func automationNodes() -> [ImmediateNode] {
    var result: [ImmediateNode] = []
    let n = self.nodes.count
    result.reserveCapacity(min(n, 1024))
    var hiddenUntil = 0
    for i in 0..<n {
      // A `firstThatFits` candidate not shown is not an item, nor is anything in it.
      if i < hiddenUntil { continue }
      if self.nodes.flags[i].contains(.hidden) { hiddenUntil = Int(self.nodes.end[i]); continue }
      let kind = self.nodes.kind[i]
      let meta = self.nodes.meta[i]
      var label: String?
      var role = AutomationRole.group
      var value: Float?
      var text: String?
      if meta >= 0 {
        let m = self.nodes.metas[meta]
        label = self.string(m.label)
        role = m.role
        value = m.value.isNaN ? nil : m.value
        // A field's text, or a control's text value (a picker's choice, a colour, a date).
        if role == .textField || !m.text.isEmpty { text = self.string(m.text) }
      } else if kind == .text {
        // A text inside a control is the control's label already.
        let parent = self.nodes.parent[i]
        if parent >= 0, self.nodes.meta[parent] >= 0, self.nodes.flags[parent].contains(.interactive) { continue }
        label = self.string(self.nodes.texts[self.nodes.payload[i]].text)
        role = .text
      }
      guard let label else { continue }
      let r = self.nodes.rect[i], c = self.nodes.clip[i]
      let x0 = max(r.x, c.x), y0 = max(r.y, c.y)
      let x1 = min(r.x + r.z, c.z), y1 = min(r.y + r.w, c.w)
      let flags = self.nodes.flags[i]
      result.append(ImmediateNode(
        index: i, id: self.nodes.id[i], role: role, label: label, rect: r,
        visibleRect: float4(x0, y0, max(0, x1 - x0), max(0, y1 - y0)), value: value,
        enabled: !flags.contains(.disabled), selected: flags.contains(.selected), parent: Int(self.nodes.parent[i]),
        text: text
      ))
    }
    return result
  }

  /// The visible node labelled `label` (exactly), the innermost and topmost if several match.
  public func node(labelled label: String) -> ImmediateNode? {
    self.automationNodes().last { $0.label == label && $0.isVisible }
  }

  /// How many nodes the last frame recorded, and how many of its texts the text cache had laid
  /// out already: for tests and `perf`.
  public var stats: (nodes: Int, textHits: Int, textMisses: Int, longestProbe: Int) {
    (self.nodes.count, self.textCache.hits, self.textCache.misses, self.interactions.table.longestProbe)
  }

  /// Ids recorded more than once in the last frame: widgets that share state by mistake (debug
  /// builds only; empty otherwise).
  public var duplicates: [UInt64] { self.duplicateIDs }

  /// The parent of node `index` in the last frame, -1 for the root.
  func parentIndex(_ index: Int) -> Int { Int(self.nodes.parent[index]) }

  /// Resets `stats`' text counts.
  public func resetStats() {
    self.textCache.resetStats()
  }
}
