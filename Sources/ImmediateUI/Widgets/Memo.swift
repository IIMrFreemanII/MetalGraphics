import MetalGraphicsCore
import simd

/// What `ui.memo` keeps per id across frames: where its nodes were in the frame that last recorded
/// or copied them, the key they were recorded for, and what has to hold for a copy to be right.
@usableFromInline
struct MemoState: BitwiseCopyable {
  @usableFromInline var key: UInt64 = 0
  /// The frame whose columns hold its range (recorded or copied in it); 0 for none.
  @usableFromInline var frame: UInt32 = 0
  /// Its nodes in that frame, `start..<end`.
  var start: Int32 = 0
  var end: Int32 = 0
  /// The rows of the side columns its nodes point at, in that frame (first, one past the last).
  var paints = SIMD2<Int32>.zero
  var texts = SIMD2<Int32>.zero
  var metas = SIMD2<Int32>.zero
  var images = SIMD2<Int32>.zero
  var effects = SIMD2<Int32>.zero
  /// The arena bytes its texts were written into in that frame, and its ids in that frame's Tab order.
  var arena = SIMD2<Int32>.zero
  var focus = SIMD2<Int32>.zero
  /// What it was recorded in: the theme the widgets read, the window's (its typography), the
  /// theme slot its nodes draw in, and whether its parent took no hits.
  var themeSerial: UInt64 = 0
  var windowSerial: UInt64 = 0
  var themeIndex: Int8 = 0
  var noHit = false
  /// Whether its range can be copied at all: false when the closure keeps state the copy would
  /// not carry (a pool other than the interaction one, an overlay, a scroll view, a capture...).
  var copyable = false
  /// Whether next frame must run the closure whatever the key: what was recorded showed input
  /// (hover, a press, focus) or asked for another frame (an animation, a click's result).
  var mustRerun = true
  /// Its one root's content size, as layout measured it (width fit and least, height fit and
  /// least), and the frame that layout ran in: what a copy offered the same room hands its parent.
  var measured = float4.zero
  var measuredFrame: UInt32 = 0
  @inlinable init() {}
}

/// What every `ui.memo` call of a frame reads of the context, in one value read once per call: the
/// input that decides whether it may copy, set when the frame begins, and whether a memo is open.
struct MemoFrame: BitwiseCopyable {
  /// Whether `ui.memo` copies at all (tests turn it off to compare).
  var enabled = true
  /// Whether adjacent copies are made as one (tests turn it off to compare).
  var batching = true
  /// How many memo closures are running: one inside another is recorded as plain content.
  var depth: Int32 = 0
  var frame: UInt32 = 0
  /// A key went down or text was typed: every memo runs its closure (a shortcut may be taken in it).
  var keys = false
  /// The node `resolveHover` found in last frame's columns, -1 for none.
  var hoverIndex: Int32 = -1
  /// The pointer in the content's coordinates, and whether it may reach it.
  var pointerInside = false
  var pointer = float2.zero
  /// The window's theme's serial (its typography).
  var windowSerial: UInt64 = 0
}

/// A memo recorded or copied this frame, for the layout passes: its range, its slot, and whether
/// layout may keep last frame's sizes in it (`clean`: copied, one root, measured last frame).
struct MemoRun: BitwiseCopyable {
  var start: Int32
  var end: Int32
  var slot: Int32
  /// One root: `end[start] == end`. Only such a range is laid out by its root's measured size.
  var single: Bool
  var clean: Bool
  /// Its root's size and top left in the frame it was copied from.
  var lastSize: float2
  var lastOrigin: float2
}

/// A key for `ui.memo`: a hash of what a memoised subtree reads, built without allocating.
///
///     let key = MemoKey(row.id).with(row.title).with(row.isDone).value
///     ui.memo(row.id, key: key) { rowView(row) }
public struct MemoKey: Sendable {
  /// The hash, for `ui.memo(_:key:_:)`.
  public var value: UInt64

  @inlinable public init() { self.value = 0x6A09_E667_F3BC_C909 }
  @inlinable public init(_ value: UInt64) { self.init(); self = self.with(value) }
  @inlinable public init(_ value: Int) { self.init(UInt64(bitPattern: Int64(value))) }

  @inlinable public func with(_ v: UInt64) -> MemoKey {
    var k = self
    k.value = IDHash.hash(v, seed: self.value)
    return k
  }
  @inlinable public func with(_ v: Int) -> MemoKey { self.with(UInt64(bitPattern: Int64(v))) }
  @inlinable public func with(_ v: Bool) -> MemoKey { self.with(UInt64(v ? 1 : 2)) }
  @inlinable public func with(_ v: Float) -> MemoKey { self.with(UInt64(v.bitPattern)) }
  @inlinable public func with(_ v: Double) -> MemoKey { self.with(v.bitPattern) }
  @inlinable public func with(_ v: float4) -> MemoKey {
    self.with(UInt64(v.x.bitPattern) | UInt64(v.y.bitPattern) << 32).with(UInt64(v.z.bitPattern) | UInt64(v.w.bitPattern) << 32)
  }
  @inlinable public func with(_ v: TextRole) -> MemoKey { self.with(UInt64(v.raw)) }
  /// Anything hashable, by its `hashValue` (a `String` hashes without allocating).
  @inlinable public func with<T: Hashable>(_ v: T) -> MemoKey { self.with(UInt64(truncatingIfNeeded: v.hashValue)) }
}

extension ImmediateContext {
  /// A memoised subtree: `content`, recorded under the id scope of `id` (as `ui.id(id) { … }`),
  /// run only when `key` changed since last frame. With the same key its nodes are copied from
  /// last frame's columns (texts, paints and all, a copy per column) and laid out from last
  /// frame's sizes when offered the same room: a static row of a long list costs a copy, not a
  /// recording and a layout.
  ///
  ///     for row in rows {
  ///       ui.memo(row.id, key: MemoKey(row.id).with(row.title).with(row.done).value) {
  ///         rowView(row)
  ///       }
  ///     }
  ///
  /// `key` is the caller's hash of everything `content` reads: the row's data, and anything else
  /// it reads that can change (a selection, a flag, `ui.size`, a value from a model). What it
  /// leaves out shows stale. Input to the subtree needs nothing: hover, a press or focus on a
  /// widget inside, the pointer over it, any key press, a theme switch, and an animation or click
  /// in it run `content` again by themselves. `docs/ImmediateMode.md`, *Memoised subtrees*.
  @inlinable
  public func memo<ID: Hashable>(_ id: ID, key: UInt64, _ content: () -> Void) {
    self.memo(hashed: UInt64(truncatingIfNeeded: id.hashValue), key: key, content)
  }

  /// `memo(_:key:_:)` under the loop index `index`, as `ui.id(index:)`: cheaper than hashing a key.
  @inlinable
  public func memo(index: Int, key: UInt64, _ content: () -> Void) {
    self.memo(hashed: UInt64(bitPattern: Int64(index)), key: key, content)
  }

  @usableFromInline
  func memo(hashed: UInt64, key: UInt64, _ content: () -> Void) {
    // The id scope, as `pushID`.
    var ids = self.idStack
    let id = IDHash.hash(hashed, seed: ids.base[ids.count - 1])
    ids.append(id)
    self.idStack = ids
    defer { self.idStack.count -= 1 }
    let f = self.memoFrame
    // Nested in another memo's recording (the outer range holds it), in a closed menu's walk, or a
    // direct child of a sliding stack (whose effect the slide rewrites): recorded as plain content.
    guard f.enabled, f.depth == 0, !self.menuClosedPass, self.current != self.slideParent else {
      content()
      return
    }
    let slot = self.memos.slot(for: id, frame: f.frame)
    let state = self.memos.values[slot]
    // Last frame's range is in `previousNodes` only if it was recorded or copied last frame.
    let present = state.frame != 0 && state.frame == f.frame &- 1
    let touched = present && self.memoTouchedByInput(state, f)
    if present, !touched, state.key == key, state.copyable, !state.mustRerun, !f.keys,
       state.windowSerial == f.windowSerial, state.themeIndex == self.currentThemeIndex,
       state.themeSerial == self.theme.serial, self.copyMemo(slot, state)
    {
      return
    }
    self.recordMemo(slot, key: key, touched: touched, content)
  }

  /// Whether this frame's input may reach last frame's range: the hovered, pressed or focused
  /// widget is in it, or the pointer is over it.
  @inline(__always)
  private func memoTouchedByInput(_ s: MemoState, _ f: MemoFrame) -> Bool {
    let start = Int(s.start), end = Int(s.end)
    if f.hoverIndex >= s.start, f.hoverIndex < s.end { return true }
    let active = self.activeID, focused = self.focusID
    if active != 0 {
      let id = self.previousNodes.id
      for j in start..<end where id.base[j] == active { return true }
    }
    if focused != 0 {
      let order = self.lastFocusOrder
      for k in Int(s.focus.x)..<Int(s.focus.y) where order.base[k] == focused { return true }
    }
    if f.pointerInside {
      let p = f.pointer
      let prev = self.previousNodes
      var j = start
      while j < end {
        let r = prev.rect.base[j], c = prev.clip.base[j]
        if p.x >= max(r.x, c.x), p.x < min(r.x + r.z, c.z), p.y >= max(r.y, c.y), p.y < min(r.y + r.w, c.w) { return true }
        j = Int(prev.end.base[j])
      }
    }
    return false
  }

  /// Runs `content`, and notes what it recorded and whether a later frame may copy it.
  private func recordMemo(_ slot: Int32, key: UInt64, touched: Bool, _ content: () -> Void) {
    // Its range starts where the copies pending end.
    if self.memoBatchPending { self.flushMemoBatch() }
    self.memoRecords &+= 1
    let start = self.nodes.count
    let paints = Int32(self.nodes.paints.count), texts = Int32(self.nodes.texts.count), metas = Int32(self.nodes.metas.count)
    let images = Int32(self.nodes.images.count), effects = Int32(self.nodes.effects.count)
    let arena = self.arena.pointee.count
    let focus = Int32(self.focusOrder.count)
    let others = self.memoSideRecords, touches = self.memoPoolTouches, interactions = self.interactions.touches
    let windows = self.memoWindowsSeen
    let wants = self.wantsFrame, wake = self.nextWake
    self.wantsFrame = false
    self.nextWake = nil
    self.memoFrame.depth += 1
    content()
    self.memoFrame.depth -= 1
    let asked = self.wantsFrame || self.nextWake != nil
    self.wantsFrame = self.wantsFrame || wants
    if let wake { self.nextWake = min(wake, self.nextWake ?? wake) }

    let end = self.nodes.count
    let focusEnd = Int32(self.focusOrder.count)
    var copyable = self.memoSideRecords == others && self.memoPoolTouches == touches && self.memoWindowsSeen == windows
      && (self.keyScopes.count == 0 || focusEnd == focus)
    // What its nodes point at must be in the rows recorded with them, and be a kind whose payload
    // a copy knows how to move.
    let n = self.nodes
    let paintsEnd = Int32(n.paints.count), textsEnd = Int32(n.texts.count), metasEnd = Int32(n.metas.count)
    let imagesEnd = Int32(n.images.count), effectsEnd = Int32(n.effects.count)
    let theme = self.currentThemeIndex
    let unsafeFlags = NodeFlags([.overlay, .hidden, .modal]).rawValue
    var interactive: UInt32 = 0
    var shown = false
    let hover = self.hoverID, active = self.activeID, focused = self.focusID
    for j in start..<end {
      let k = n.kind.base[j], p = n.payload.base[j]
      let id = n.id.base[j]
      if id != 0, id == hover || id == active || id == focused { shown = true }
      guard copyable else { continue }
      switch k {
      case .vstack, .hstack, .zstack, .spacer, .shape, .divider, .custom:
        if p != -1 { copyable = false }
      case .text:
        if p < texts || p >= textsEnd || n.texts.base[Int(p)].rich >= 0 { copyable = false }
      case .image:
        if p < images || p >= imagesEnd { copyable = false }
      default:
        copyable = false
      }
      if n.flags.base[j].rawValue & unsafeFlags != 0 || n.themeIndex.base[j] != theme { copyable = false }
      let pt = n.paint.base[j], m = n.meta.base[j], e = n.effect.base[j]
      if pt != -1, pt < paints || pt >= paintsEnd { copyable = false }
      if m != -1, m < metas || m >= metasEnd { copyable = false }
      if e != -1, e < effects || e >= effectsEnd { copyable = false }
      if n.interact.base[j] >= 0 { interactive &+= 1 }
    }
    // Every interaction slot it asked for is one of its nodes': a copy touches those.
    if self.interactions.touches &- interactions != interactive { copyable = false }
    if focused != 0 {
      for k in Int(focus)..<Int(focusEnd) where self.focusOrder.base[k] == focused { shown = true }
    }

    var s = self.memos.values[slot]
    s.key = key
    s.frame = self.frame
    s.start = Int32(start)
    s.end = Int32(end)
    s.paints = SIMD2(paints, paintsEnd)
    s.texts = SIMD2(texts, textsEnd)
    s.metas = SIMD2(metas, metasEnd)
    s.images = SIMD2(images, imagesEnd)
    s.effects = SIMD2(effects, effectsEnd)
    s.arena = SIMD2(arena, self.arena.pointee.count)
    s.focus = SIMD2(focus, focusEnd)
    s.themeSerial = self.theme.serial
    s.windowSerial = self.memoFrame.windowSerial
    s.themeIndex = theme
    s.noHit = self.nodes.flags[self.current].contains(.noHit)
    s.copyable = copyable
    s.mustRerun = touched || shown || asked
    self.memos.values[slot] = s
    if copyable, end > start {
      self.memoRuns.append(MemoRun(
        start: Int32(start), end: Int32(end), slot: slot, single: n.end.base[start] == Int32(end), clean: false,
        lastSize: .zero, lastOrigin: .zero))
    }
  }

  /// Takes last frame's range of memo `slot` for a copy under the open container. The copy is
  /// not made here: a memo whose range, side rows, texts and Tab entries follow the pending one's
  /// (and that goes under the same container) joins its batch, and `flushMemoBatch` copies the
  /// batch's range as one. False, taking nothing, when the open container's `hitTesting` differs
  /// from the one it was recorded in (its nodes carry that flag).
  private func copyMemo(_ slot: Int32, _ state: MemoState) -> Bool {
    let parent = self.current
    guard state.noHit == self.nodes.flags[parent].contains(.noHit) else { return false }
    if self.memoBatchPending {
      let b = self.memoBatch
      if self.memoBatchParent == parent, state.start == b.end, state.paints.x == b.paints.y,
         state.texts.x == b.texts.y, state.metas.x == b.metas.y, state.images.x == b.images.y,
         state.effects.x == b.effects.y, state.arena.x == b.arena.y, state.focus.x == b.focus.y
      {
        var e = b
        e.end = state.end
        e.paints.y = state.paints.y
        e.texts.y = state.texts.y
        e.metas.y = state.metas.y
        e.images.y = state.images.y
        e.effects.y = state.effects.y
        e.arena.y = state.arena.y
        e.focus.y = state.focus.y
        self.memoBatch = e
        self.memoBatchSlots.append(slot)
        return true
      }
      self.flushMemoBatch()
    }
    self.memoBatch = state
    self.memoBatchParent = parent
    self.memoBatchSlots.removeAll()
    self.memoBatchSlots.append(slot)
    self.memoBatchPending = true
    if !self.memoFrame.batching { self.flushMemoBatch() }
    return true
  }

  /// Makes the pending copies: one copy of every column for the whole range, one pass moving the
  /// indices, one moving the texts, the roots linked as the open container's last children in
  /// order, and every memo in the batch noted as copied (its place now, and its run for layout).
  /// Called before anything appends a node, closes a container, or reads the node columns.
  @usableFromInline
  func flushMemoBatch() {
    guard self.memoBatchPending else { return }
    self.memoBatchPending = false
    self.memoFlushes &+= 1
    let b = self.memoBatch
    let parent = self.memoBatchParent
    let frame = self.memoFrame.frame
    let arena = self.arena, previousArena = self.previousArena
    let newArena = arena.pointee.count
    let newStart = self.nodes.count
    // Laid-out texts stay in the text cache while used; a copy touches them often enough for its
    // eviction (120 frames unused) never to reach them.
    let cache: TextCache? = frame & 31 == 0 ? self.textCache : nil
    let seen = self.interactions.lastFrame.base
    // Both frames' columns through pointers: one access each, no copy of the column table.
    let side: SIMD8<Int32> = withUnsafeMutablePointer(to: &self.nodes) { np in
      withUnsafeMutablePointer(to: &self.previousNodes) { pp in
        Self.copyNodes(
          b, into: np, from: pp, parent: parent, frame: frame, arena: arena, previousArena: previousArena, cache: cache, seen: seen)
      }
    }

    // Their widgets in the Tab order where they were recorded.
    let focus0 = Int32(self.focusOrder.count)
    if b.focus.y > b.focus.x {
      let previousOrder = self.lastFocusOrder
      for k in Int(b.focus.x)..<Int(b.focus.y) { self.focusOrder.append(previousOrder.base[k]) }
    }

    // Each memo: where it is now, and its run for layout.
    let slots = self.memoBatchSlots
    let end = self.nodes.end.base
    let prevSize = self.previousNodes.size.base, prevRect = self.previousNodes.rect.base
    let da = newArena - b.arena.x
    var i = 0
    while i < slots.count {
      let slot = slots.base[i]
      var s = self.memos.values[slot]
      let oldStart = Int(s.start)
      let count = s.end &- s.start
      let start = Int32(newStart) &+ (s.start &- b.start)
      s.frame = frame
      s.start = start
      s.end = start &+ count
      s.paints &+= side[0]
      s.texts &+= side[1]
      s.metas &+= side[2]
      s.images &+= side[3]
      s.effects &+= side[4]
      s.arena &+= da
      let f0 = focus0 &+ (s.focus.x &- b.focus.x)
      s.focus = SIMD2(f0, f0 &+ (s.focus.y &- s.focus.x))
      self.memos.values[slot] = s
      if count > 0 {
        let single = end[Int(start)] == start &+ count
        let r = prevRect[oldStart]
        self.memoRuns.append(MemoRun(
          start: start, end: start &+ count, slot: slot, single: single,
          clean: single && s.measuredFrame == frame &- 1, lastSize: prevSize[oldStart], lastOrigin: float2(r.x, r.y)))
      }
      i += 1
    }
    self.memoCopies &+= slots.count
    self.memoBatchSlots.removeAll()
  }

  /// The copy itself, on the two frames' columns: `s`'s range (a memo's, or a batch's of
  /// adjacent ones). Returns how far each side column's rows moved (paints, texts, metas,
  /// images, effects).
  private static func copyNodes(
    _ s: MemoState, into np: UnsafeMutablePointer<Nodes>, from pp: UnsafeMutablePointer<Nodes>, parent: Int32, frame: UInt32,
    arena: UnsafeMutablePointer<TextArena>, previousArena: UnsafeMutablePointer<TextArena>, cache: TextCache?,
    seen: UnsafeMutablePointer<UInt32>
  ) -> SIMD8<Int32> {
    let oldStart = Int(s.start), oldEnd = Int(s.end), count = oldEnd - oldStart
    let newStart = np.pointee.count

    // The side columns first: their offsets move the node columns' indices. An empty range costs
    // nothing.
    let dp = Self.copyRows(&np.pointee.paints, pp.pointee.paints, s.paints)
    let dt = Self.copyRows(&np.pointee.texts, pp.pointee.texts, s.texts)
    let dm = Self.copyRows(&np.pointee.metas, pp.pointee.metas, s.metas)
    let di = Self.copyRows(&np.pointee.images, pp.pointee.images, s.images)
    let de = Self.copyRows(&np.pointee.effects, pp.pointee.effects, s.effects)
    let side = SIMD8<Int32>(dp, dt, dm, di, de, 0, 0, 0)
    guard count > 0 else { return side }

    // The texts' bytes: last frame's arena is reset next frame, so they move into this one's.
    let a0 = s.arena.x, a1 = s.arena.y
    let newArena = arena.pointee.count
    if a1 > a0 {
      arena.pointee.append(UnsafeBufferPointer(start: previousArena.pointee.bytes.base + Int(a0), count: Int(a1 - a0)))
    }
    let da = newArena - a0
    if s.texts.y > s.texts.x {
      let texts = np.pointee.texts.base
      for k in Int(s.texts.x &+ dt)..<Int(s.texts.y &+ dt) {
        texts[k].text = Self.movedText(texts[k].text, a0, a1, da, arena, previousArena)
        if let cache, texts[k].layout >= 0 { cache.touch(texts[k].layout, frame: frame) }
      }
    }
    if s.metas.y > s.metas.x {
      let metas = np.pointee.metas.base
      for k in Int(s.metas.x &+ dm)..<Int(s.metas.y &+ dm) {
        metas[k].label = Self.movedText(metas[k].label, a0, a1, da, arena, previousArena)
        metas[k].text = Self.movedText(metas[k].text, a0, a1, da, arena, previousArena)
        metas[k].help = Self.movedText(metas[k].help, a0, a1, da, arena, previousArena)
      }
    }

    // The node columns: one reservation, one copy each.
    np.pointee.appendUninitialized(count)
    Self.blit(np.pointee.kind, pp.pointee.kind, newStart, oldStart, count)
    Self.blit(np.pointee.flags, pp.pointee.flags, newStart, oldStart, count)
    Self.blit(np.pointee.parent, pp.pointee.parent, newStart, oldStart, count)
    Self.blit(np.pointee.firstChild, pp.pointee.firstChild, newStart, oldStart, count)
    Self.blit(np.pointee.lastChild, pp.pointee.lastChild, newStart, oldStart, count)
    Self.blit(np.pointee.nextSibling, pp.pointee.nextSibling, newStart, oldStart, count)
    Self.blit(np.pointee.end, pp.pointee.end, newStart, oldStart, count)
    Self.blit(np.pointee.id, pp.pointee.id, newStart, oldStart, count)
    Self.blit(np.pointee.spec, pp.pointee.spec, newStart, oldStart, count)
    Self.blit(np.pointee.size, pp.pointee.size, newStart, oldStart, count)
    Self.blit(np.pointee.minSize, pp.pointee.minSize, newStart, oldStart, count)
    Self.blit(np.pointee.rect, pp.pointee.rect, newStart, oldStart, count)
    Self.blit(np.pointee.clip, pp.pointee.clip, newStart, oldStart, count)
    Self.blit(np.pointee.paint, pp.pointee.paint, newStart, oldStart, count)
    Self.blit(np.pointee.payload, pp.pointee.payload, newStart, oldStart, count)
    Self.blit(np.pointee.interact, pp.pointee.interact, newStart, oldStart, count)
    Self.blit(np.pointee.meta, pp.pointee.meta, newStart, oldStart, count)
    Self.blit(np.pointee.effect, pp.pointee.effect, newStart, oldStart, count)
    Self.blit(np.pointee.themeIndex, pp.pointee.themeIndex, newStart, oldStart, count)

    // One pass moving every index: into the range by the shift, out of it to the open container
    // (a parent) or to none (a sibling after it).
    let d = Int32(newStart - oldStart)
    let lo = Int32(oldStart), hi = Int32(oldEnd)
    let n = np.pointee
    let kind = n.kind.base, flags = n.flags.base, parents = n.parent.base, first = n.firstChild.base
    let last = n.lastChild.base, next = n.nextSibling.base, end = n.end.base, paint = n.paint.base
    let payload = n.payload.base, interact = n.interact.base, meta = n.meta.base, effect = n.effect.base
    let reach = ~NodeFlags.reach.rawValue
    for j in newStart..<(newStart + count) {
      flags[j].rawValue &= reach
      let p = parents[j]
      parents[j] = p < lo ? parent : p &+ d
      if first[j] >= 0 { first[j] &+= d }
      if last[j] >= 0 { last[j] &+= d }
      let ns = next[j]
      next[j] = ns < 0 || ns >= hi ? -1 : ns &+ d
      end[j] &+= d
      if paint[j] >= 0 { paint[j] &+= dp }
      if meta[j] >= 0 { meta[j] &+= dm }
      if effect[j] >= 0 { effect[j] &+= de }
      switch kind[j] {
      case .text: payload[j] &+= dt
      case .image: payload[j] &+= di
      default: break
      }
      // Its widget state lives on, as if the widget had been recorded.
      if interact[j] >= 0 { seen[Int(interact[j])] = frame }
    }
    // Every root linked as the open container's next last child, in order, as `append` links one.
    let tail = last[Int(parent)]
    if tail >= 0 { next[Int(tail)] = Int32(newStart) } else { first[Int(parent)] = Int32(newStart) }
    var j = newStart, lastRoot = -1
    while j < newStart + count {
      if lastRoot >= 0 { next[lastRoot] = Int32(j) }
      lastRoot = j
      j = Int(end[j])
    }
    next[lastRoot] = -1
    last[Int(parent)] = Int32(lastRoot)
    return side
  }

  /// `text` moved from last frame's arena: by `delta` when it lies in the memo's bytes
  /// (`a0..<a1`, copied already), else copied on its own (a text made before the memo began). A
  /// literal points at the binary and stays.
  @inline(__always)
  private static func movedText(
    _ text: ImText, _ a0: Int32, _ a1: Int32, _ delta: Int32,
    _ arena: UnsafeMutablePointer<TextArena>, _ previous: UnsafeMutablePointer<TextArena>
  ) -> ImText {
    guard text.pointer == nil, text.length > 0 else { return text }
    if text.offset >= a0, text.offset + text.length <= a1 {
      return ImText(pointer: nil, offset: text.offset + delta, length: text.length)
    }
    let start = arena.pointee.count
    arena.pointee.append(UnsafeBufferPointer(start: previous.pointee.bytes.base + Int(text.offset), count: Int(text.length)))
    return ImText(pointer: nil, offset: start, length: text.length)
  }

  /// Copies `count` rows of `source` from `from` onto the rows of `column` at `to`, already
  /// reserved: one copy.
  @inline(__always)
  private static func blit<T: BitwiseCopyable>(_ column: Column<T>, _ source: Column<T>, _ to: Int, _ from: Int, _ count: Int) {
    (column.base + to).update(from: source.base + from, count: count)
  }

  /// Appends `rows` of `source` to `column`, returning how far their indices moved. Nothing for
  /// an empty range.
  @inline(__always)
  private static func copyRows<T: BitwiseCopyable>(_ column: inout Column<T>, _ source: Column<T>, _ rows: SIMD2<Int32>) -> Int32 {
    let delta = Int32(column.count) - rows.x
    let count = Int(rows.y - rows.x)
    guard count > 0 else { return delta }
    (column.appendUninitialized(count)).update(from: source.base + Int(rows.x), count: count)
    return delta
  }

  /// How many rows the per-frame records a copy cannot redo hold: what a closure that grows any
  /// of them makes uncopyable (they only grow while recording).
  private var memoSideRecords: Int {
    let n = self.nodes
    return n.richs.count + n.overlays.count + n.glyphs.count + n.canvases.count + n.canvasRows.count + n.charts.count
      + self.geometryNodes.count + self.slideStacks.count + self.slideAnimations.count + self.captures.count
      + self.outlineRequests.count + self.pinnedFrames.count + self.scopedThemes.count + self.focusableScopes.count
  }

  /// Slots asked of every pool but the interaction one (whose a copy keeps by its nodes).
  private var memoPoolTouches: UInt32 {
    self.scrolls.touches &+ self.animations.touches &+ self.toggles.touches &+ self.plays.touches
      &+ self.slides.touches &+ self.fields.touches &+ self.pickers.touches &+ self.colorStates.touches
      &+ self.calendars.touches &+ self.geometries.touches &+ self.chartSlots.touches &+ self.transitions.touches
      &+ self.glyphSlots.touches &+ self.canvasRanges.touches &+ self.navigations.touches
  }

  /// How many presented windows have been recorded this frame.
  private var memoWindowsSeen: Int {
    guard !self.windows.isEmpty else { return 0 }
    var count = 0
    for w in self.windows where w.lastFrame == self.frame { count += 1 }
    return count
  }
}
