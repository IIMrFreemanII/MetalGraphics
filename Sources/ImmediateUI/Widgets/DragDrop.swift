import MetalGraphicsCore
import simd

/// In-window drag and drop: a `draggable` carries an `Int` payload (an index the app maps) to a
/// `dropTarget` in the same window. What leaves the window (files, other apps) is not covered.
@usableFromInline
enum DragMetrics {
  /// How far the pointer moves with the button held before a drag starts. The retained
  /// `DragSession.threshold` is 3; the immediate widget takes 4.
  static let threshold: Float = 4
  /// The drag session's slot in the scroll pool: one at a time, whichever draggable owns it.
  /// Its fields are repurposed: `offset.x` the payload as `Int32` bits, `offset.y` 1 once the
  /// drag has started (0 while it is only a press), `origin` where the press began and
  /// `contentSize` the source's id as two `UInt32` bit patterns (x low, y high).
  static let sessionKey: UInt64 = 0xD4A6_D40B_5E55_1011
}

extension ImmediateContext {
  /// A box around `content` that can be dragged: the pointer pressed on it and moved more than
  /// 4 points starts a drag carrying `payload` (an `Int32`'s worth). While it lasts, a small
  /// capsule showing the box's `.help`, or the payload, follows the pointer; release over a
  /// `dropTarget` delivers it. `.draggable` immediate. Automation finds the box by its id (or
  /// its `.help`).
  ///
  ///     ui.draggable("card 3", payload: 3, .padding(8).background(.controlBackground)) { ui.text("Card 3") }
  public func draggable(_ id: ImText, payload: Int, _ style: Style = .none, content: () -> Void) {
    let key = self.id(id)
    let disabled = style.flags.contains(.disabled)
    let state = self.interact(key, disabled: disabled)
    let session = self.scrolls.slot(for: DragMetrics.sessionKey, frame: self.frame)
    var mine = false
    if !disabled, self.activeID == key {
      var s = self.scrolls.values[session]
      let source = Self.sourceID(s)
      if self.input.leftMouseDown || source != key {
        // A new press: remember where, and whose.
        s.offset = float2(Float(bitPattern: UInt32(truncatingIfNeeded: payload)), 0)
        s.origin = self.pointer
        s.contentSize = float2(Float(bitPattern: UInt32(truncatingIfNeeded: key)), Float(bitPattern: UInt32(truncatingIfNeeded: key >> 32)))
      }
      if s.offset.y == 0, simd_distance(self.pointer, s.origin) > DragMetrics.threshold { s.offset.y = 1 }
      self.scrolls.values[session] = s
      mine = s.offset.y == 1
      if mine {
        self.wantsFrame = true
        self.pointerStyle = .grabActive
      }
    } else if Self.sourceID(self.scrolls.values[session]) == key, self.scrolls.values[session].offset.y != 0 {
      // The press is over: the session is no one's.
      self.scrolls.values[session].offset.y = 0
      self.scrolls.values[session].contentSize = .zero
    }
    if state.hovered, !mine, !disabled { self.pointerStyle = .grabIdle }

    let meta = self.nodes.metas.append(NodeMeta(label: style.help.isEmpty ? id : style.help, role: .group, value: mine ? 1 : 0))
    var s = style
    s.help = .empty
    self.open(.zstack, s, id: key, align: float2(0.5, 0.5), flags: .interactive, interact: state.slot, meta: meta)
    content()
    self.close()

    if mine {
      // What follows the pointer, over everything and not hit.
      let theme = self.theme
      self.openOverlay(
        IDHash.hash(5, seed: key), anchor: -1, placement: .pointer, point: self.pointer + float2(12, 12),
        Style().background(.accent).capsule().padding(horizontal: theme.spacing.sm, vertical: theme.spacing.xxxs).opacity(0.85))
      self.nodes.flags[self.current].remove(.interactive)
      if style.help.isEmpty {
        self.appendText("\(payload)", role: .footnote, color: .accentForeground, lineLimit: 1, style: Style())
      } else {
        self.appendText(style.help, role: .footnote, color: .accentForeground, lineLimit: 1, style: Style())
      }
      self.close()
    }
  }

  /// A box around `content` that a drag can be dropped on: returns the dropped payload on the
  /// frame the button comes up over it, else nil. While a drag hovers it, `content` is told
  /// `isTargeted` so it can highlight. `.dropDestination` immediate; the hit is last frame's
  /// rect, so a target holding buttons still takes drops over them.
  ///
  ///     let dropped = ui.dropTarget("column", .padding(8)) { targeted in ui.text(targeted ? "Drop here" : "Column") }
  ///     if let card = dropped { move(card) }
  @discardableResult
  public func dropTarget(_ id: ImText, _ style: Style = .none, content: (_ isTargeted: Bool) -> Void) -> Int? {
    let key = self.id(id)
    let state = self.interact(key, disabled: true)
    let session = self.scrolls.slot(for: DragMetrics.sessionKey, frame: self.frame)
    let s = self.scrolls.values[session]
    let source = Self.sourceID(s)
    // A drag is live while its source still holds the button and it moved far enough.
    let live = s.offset.y == 1 && source != 0 && self.activeID == source
    let r = self.interactions.values[state.slot].rect, c = self.interactions.values[state.slot].clip
    let p = self.pointer
    let inside = r.z > 0 && p.x >= max(r.x, c.x) && p.x < min(r.x + r.z, c.z) && p.y >= max(r.y, c.y) && p.y < min(r.y + r.w, c.w)
    let targeted = live && inside && self.pointerInside
    var dropped: Int?
    if targeted, self.input.leftMouseUp { dropped = Int(Int32(bitPattern: s.offset.x.bitPattern)) }
    if targeted { self.wantsFrame = true }

    let meta = self.nodes.metas.append(NodeMeta(label: id, role: .group, value: targeted ? 1 : 0))
    var box = style
    box.help = .empty
    self.open(.zstack, box, id: key, align: float2(0.5, 0.5), flags: .interactive, interact: state.slot, meta: meta)
    // Its own box, so what the content says stays visible to automation beside the target's label.
    self.open(.zstack, Style(), align: float2(0.5, 0.5))
    content(targeted)
    self.close()
    self.close()
    return dropped
  }

  /// The id of the draggable that owns a session, 0 for none.
  @inline(__always)
  static func sourceID(_ s: ScrollState) -> UInt64 {
    UInt64(s.contentSize.x.bitPattern) | UInt64(s.contentSize.y.bitPattern) << 32
  }
}
