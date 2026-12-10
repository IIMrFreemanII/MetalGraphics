import MetalGraphicsCore
import simd

/// Where a `capture` group was recorded: its container node and the end of its subtree.
struct CaptureEntry: BitwiseCopyable {
  var id: UInt64
  var start: Int32
  var end: Int32
}

// MARK: Theme scopes

extension ImmediateContext {
  /// How many different themes one frame can draw in: the window's and up to seven scopes'.
  static var maxThemes: Int { 8 }

  /// Its content drawn in the store's theme for `appearance`, whatever the window's is: a light
  /// panel in a dark window, or both side by side. Follows `ThemeStore.setThemes`: the theme is
  /// looked up again every frame. Records a `vstack` with `style` around `content`.
  ///
  ///     ui.hstack {
  ///       ui.colorScheme(.light, .padding(12).background(.controlBackground)) { ui.text("Light") }
  ///       ui.colorScheme(.dark, .padding(12).background(.controlBackground)) { ui.text("Dark") }
  ///     }
  ///
  /// Colours, glass, icons and the theme's spacing and radii inside follow the scope. Text is laid
  /// out in the window's typography, so the scope's theme must have the same fonts (debug builds
  /// assert it): the built-in light and dark themes do.
  public func colorScheme(_ appearance: Appearance, _ style: Style = .none, _ content: () -> Void) {
    self.theme(ThemeStore.shared.theme(for: appearance), style, content)
  }

  /// Its content drawn in `theme`. As `colorScheme(_:_:_:)`, for a theme of your own. Keep the
  /// theme (or take it from `ThemeStore`): one made in the frame is a new theme each frame, and
  /// the window redraws every frame.
  public func theme(_ theme: Theme, _ style: Style = .none, _ content: () -> Void) {
    let slot = self.themeSlot(theme)
    let savedSlot = self.currentThemeIndex
    let savedTheme: Theme = self.theme
    self.currentThemeIndex = slot
    // Widgets recorded inside read the scope's spacing, radii and editor colours.
    self.theme = self.scopedThemes[Int(slot)]
    self.open(.vstack, style, align: float2(0.5, 0.5))
    content()
    self.close()
    self.theme = savedTheme
    self.currentThemeIndex = savedSlot
  }

  /// The slot of `theme` in this frame's table, adding it. Past `maxThemes` it is the window's.
  private func themeSlot(_ theme: Theme) -> Int8 {
    let count = self.scopedThemes.count
    for k in 0..<count where self.scopedThemes[k] === theme { return Int8(k) }
    guard count < Self.maxThemes else {
      assertionFailure("ImmediateUI: more than \(Self.maxThemes) themes in one frame")
      return 0
    }
    #if DEBUG
    let window = self.scopedThemes[0]
    for raw in 0..<TextRole.themeRoles {
      let role = TextRole(raw: raw)
      assert(role.themeFont(in: window) == role.themeFont(in: theme), "ImmediateUI: a theme scope's typography must equal the window's")
    }
    #endif
    self.scopedThemes.append(theme)
    return Int8(count)
  }

  /// Sets `graphics.theme` to slot `slot` of the table (the window's for one the table lacks).
  @inline(__always)
  func useTheme(_ slot: Int8, _ graphics: Graphics2D) {
    guard slot != self.drawThemeIndex else { return }
    let k = Int(slot) < self.scopedThemes.count ? slot : 0
    self.drawThemeIndex = slot
    graphics.theme = self.scopedThemes[Int(k)]
  }
}

// MARK: Captured subtrees

/// A flat copy of some of last frame's nodes, for tests, an inspector and automation: columns of
/// plain values, filled by `ImmediateContext.snapshot(captured:into:)` and reusable (its arrays
/// keep their capacity, so a warm one allocates nothing).
public struct NodeSnapshot {
  public init() {}

  /// How many nodes it holds, in paint order (a parent before its children).
  public var count: Int { self.kind.count }
  public private(set) var kind: [NodeKind] = []
  /// 0 for the capture's direct children.
  public private(set) var depth: [Int16] = []
  /// x, y, width, height, window points, y down.
  public private(set) var rect: [float4] = []
  public private(set) var role: [AutomationRole] = []
  /// Each node's label (a control's label, a text's string, a `.help`) in `labelBytes`; empty for none.
  public private(set) var labelRange: [Range<Int32>] = []
  public private(set) var labelBytes: [UInt8] = []

  /// The label of node `i`: allocates, so for tests and automation.
  public func label(_ i: Int) -> String {
    let r = self.labelRange[i]
    return String(decoding: self.labelBytes[Int(r.lowerBound)..<Int(r.upperBound)], as: UTF8.self)
  }

  mutating func removeAll() {
    self.kind.removeAll(keepingCapacity: true)
    self.depth.removeAll(keepingCapacity: true)
    self.rect.removeAll(keepingCapacity: true)
    self.role.removeAll(keepingCapacity: true)
    self.labelRange.removeAll(keepingCapacity: true)
    self.labelBytes.removeAll(keepingCapacity: true)
  }

  mutating func append(kind: NodeKind, depth: Int16, rect: float4, role: AutomationRole, label: UnsafeRawBufferPointer) {
    self.kind.append(kind)
    self.depth.append(depth)
    self.rect.append(rect)
    self.role.append(role)
    let start = Int32(self.labelBytes.count)
    self.labelBytes.append(contentsOf: label.bindMemory(to: UInt8.self))
    self.labelRange.append(start..<Int32(self.labelBytes.count))
  }
}

extension ImmediateContext {
  /// Records `content` in a group whose node range is kept for the next frame, so `snapshot`,
  /// `outline(captured:)` and `nodeCenter` can find it by `id`. A `vstack` with `style`. Costs
  /// one table entry per frame.
  public func capture(_ id: ImText, _ style: Style = .none, _ content: () -> Void) {
    let key = self.id(id)
    let index = self.open(.vstack, style, align: float2(0.5, 0.5))
    content()
    self.close()
    self.captures.append(CaptureEntry(id: key, start: index, end: self.nodes.end[index]))
  }

  /// The bounds of the capture `id`'s content from last frame, in window points (x, y, width,
  /// height): the union of its group's visible children, which may be narrower than the group
  /// (a stack fills the width it is offered); nil before it has been drawn or when it is empty.
  /// Called at the id nesting the capture was recorded at, as the other lookups are. A walk of
  /// the group's direct children, no allocation.
  public func capturedRect(_ id: ImText) -> float4? {
    guard let entry = self.lastCapture(id) else { return nil }
    let nodes = self.lastNodes
    var minX = Float.infinity, minY = Float.infinity, maxX = -Float.infinity, maxY = -Float.infinity
    var i = Int(entry.start) + 1
    let end = Int(entry.end)
    while i < end {
      defer { i = Int(nodes.end[i]) }
      if nodes.flags[i].contains(.hidden) { continue }
      let r = nodes.rect[i]
      guard r.z > 0 || r.w > 0 else { continue }
      minX = min(minX, r.x); minY = min(minY, r.y); maxX = max(maxX, r.x + r.z); maxY = max(maxY, r.y + r.w)
    }
    guard minX <= maxX, minY <= maxY else { return nil }
    return float4(minX, minY, maxX - minX, maxY - minY)
  }

  /// Draws the layout outline (the `debugOutline` strokes) over the nodes of the capture `id`
  /// only, on top of the frame.
  public func outline(captured id: ImText) {
    self.outlineRequests.append(self.id(id))
  }

  /// Copies last frame's nodes of the capture into `snapshot` (cleared first, capacity kept): the
  /// capture's descendants, not the group itself; a hidden `firstThatFits` candidate is left out.
  public func snapshot(captured id: ImText, into snapshot: inout NodeSnapshot) {
    snapshot.removeAll()
    guard let entry = self.lastCapture(id) else { return }
    let nodes = self.lastNodes, arena = self.lastArena
    let first = Int(entry.start), end = Int(entry.end)
    var i = first + 1
    while i < end {
      if nodes.flags[i].contains(.hidden) { i = Int(nodes.end[i]); continue }
      var depth: Int16 = 0
      var p = Int(nodes.parent[i])
      while p > first { depth += 1; p = Int(nodes.parent[p]) }
      let (role, label) = self.labelOf(i, nodes, arena)
      snapshot.append(kind: nodes.kind[i], depth: depth, rect: nodes.rect[i], role: role, label: label)
      i += 1
    }
  }

  /// The middle of the visible part of the first node in the capture whose label (a control's
  /// label, a text's string, a `.help`) equals `label`, from last frame; nil if there is none.
  public func nodeCenter(captured id: ImText, label: ImText) -> float2? {
    guard let entry = self.lastCapture(id) else { return nil }
    let nodes = self.lastNodes, arena = self.lastArena
    let want = self.arena.pointee.buffer(label)
    guard want.count > 0 else { return nil }
    var i = Int(entry.start) + 1
    let end = Int(entry.end)
    while i < end {
      if nodes.flags[i].contains(.hidden) { i = Int(nodes.end[i]); continue }
      defer { i += 1 }
      let (_, text) = self.labelOf(i, nodes, arena)
      guard text.count == want.count, memcmp(text.baseAddress!, want.baseAddress!, text.count) == 0 else { continue }
      let r = nodes.rect[i], c = nodes.clip[i]
      let x0 = max(r.x, c.x), y0 = max(r.y, c.y)
      let x1 = min(r.x + r.z, c.z), y1 = min(r.y + r.w, c.w)
      guard x1 > x0, y1 > y0 else { continue }
      return float2((x0 + x1) * 0.5, (y0 + y1) * 0.5)
    }
    return nil
  }

  // MARK: Last frame

  /// The columns of the last frame: while recording, the ones `beginFrame` set aside; after the
  /// frame, the ones just recorded.
  private var lastNodes: Nodes { self.isRecording ? self.previousNodes : self.nodes }
  private var lastArena: UnsafeMutablePointer<TextArena> { self.isRecording ? self.previousArena : self.arena }

  private func lastCapture(_ id: ImText) -> CaptureEntry? {
    let key = self.id(id)
    let table = self.isRecording ? self.lastCaptures : self.captures
    for k in 0..<table.count where table[k].id == key { return table[k] }
    return nil
  }

  /// A node's automation role and label bytes (empty for none), in `arena`.
  private func labelOf(_ i: Int, _ nodes: Nodes, _ arena: UnsafeMutablePointer<TextArena>) -> (AutomationRole, UnsafeRawBufferPointer) {
    let meta = nodes.meta[i]
    if meta >= 0 {
      let m = nodes.metas[meta]
      return (m.role, arena.pointee.buffer(m.label))
    }
    if nodes.kind[i] == .text { return (.text, arena.pointee.buffer(nodes.texts[nodes.payload[i]].text)) }
    return (.group, UnsafeRawBufferPointer(start: nil, count: 0))
  }
}
