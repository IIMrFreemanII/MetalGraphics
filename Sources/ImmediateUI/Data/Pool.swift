import MetalGraphicsCore
/// State that widgets of one kind keep across frames, by id: a flat array of plain `Element`s,
/// the frame each slot was last touched in, a free list, and an `IDTable` from id to slot.
///
/// A widget asks for its slot every frame it is recorded (`slot(for:frame:)`), which marks it
/// live. `evict(before:)` frees the slots no frame has touched since: a widget that stopped being
/// recorded loses its state a few frames later, as Dear ImGui's do.
@usableFromInline
struct Pool<Element: BitwiseCopyable> {
  @usableFromInline var values: Column<Element>
  @usableFromInline var ids: Column<UInt64>
  @usableFromInline var lastFrame: Column<UInt32>
  @usableFromInline var free: Column<Int32>
  @usableFromInline var table: IDTable
  @usableFromInline let initial: Element
  /// How many times `slot(for:frame:)` was asked, wrapping: `ui.memo` compares it before and
  /// after a closure to learn whether the closure keeps state here (and so cannot be copied).
  @usableFromInline var touches: UInt32 = 0

  @inlinable
  init(initial: Element, capacity: Int = 64) {
    self.initial = initial
    self.values = Column(capacity: capacity)
    self.ids = Column(capacity: capacity)
    self.lastFrame = Column(capacity: capacity)
    self.free = Column(capacity: 16)
    self.table = IDTable(capacity: capacity)
  }

  @inlinable
  func deallocate() {
    self.values.deallocate()
    self.ids.deallocate()
    self.lastFrame.deallocate()
    self.free.deallocate()
    self.table.deallocate()
  }

  /// The slot of `id`, made with `initial` the first time, marked as touched in `frame`.
  @inlinable
  mutating func slot(for id: UInt64, frame: UInt32) -> Int32 {
    self.touches &+= 1
    var slot = self.table.find(id)
    if slot < 0 {
      if self.free.count > 0 {
        self.free.count -= 1
        slot = self.free.base[self.free.count]
        self.values[slot] = self.initial
        self.ids[slot] = id
        self.lastFrame[slot] = frame
      } else {
        slot = self.values.append(self.initial)
        self.ids.append(id)
        self.lastFrame.append(frame)
      }
      self.table.insert(id, slot)
    } else {
      self.lastFrame[slot] = frame
    }
    return slot
  }

  /// The slot of `id` if it has one, without touching it; -1 otherwise.
  @inlinable
  mutating func existing(_ id: UInt64) -> Int32 {
    self.table.find(id)
  }

  /// Frees every slot last touched before `frame`, except those last touched in a pinned frame
  /// (a covered navigation page's: they come back when it is shown again).
  @inlinable
  mutating func evict(before frame: UInt32, pinned: Column<PinnedFrame>? = nil) {
    for i in 0..<self.values.count {
      let last = self.lastFrame.base[i]
      if last < frame, self.ids.base[i] != 0, !(pinned.map { Pool.isPinned(last, $0) } ?? false) {
        self.table.remove(self.ids.base[i])
        self.ids.base[i] = 0
        self.free.append(Int32(i))
      }
    }
  }

  @inlinable
  static func isPinned(_ frame: UInt32, _ pinned: Column<PinnedFrame>) -> Bool {
    for k in 0..<pinned.count where pinned[k].frame == frame { return true }
    return false
  }

  /// How many slots are live.
  @inlinable
  var liveCount: Int { self.values.count - self.free.count }
}
