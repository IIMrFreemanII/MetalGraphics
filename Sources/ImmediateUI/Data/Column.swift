import MetalGraphicsCore
/// A growable array of plain values in memory this column owns: no copy-on-write, no uniqueness
/// check, no reference counting, no bounds check in release builds. The storage of every node,
/// pool and arena in `ImmediateUI`.
///
/// It is a struct holding a pointer, so copying one copies the pointer, not the elements: only
/// its owner (an `ImmediateContext`, always a `final class`) keeps one, and frees it with
/// `deallocate()`. `removeAll()` keeps the capacity, so a frame that records what the last one did
/// allocates nothing. Growth doubles, and is rare once the window has drawn its largest frame.
@usableFromInline
struct Column<Element: BitwiseCopyable> {
  @usableFromInline var base: UnsafeMutablePointer<Element>
  @usableFromInline var count: Int = 0
  @usableFromInline var capacity: Int

  @inlinable
  init(capacity: Int = 64) {
    self.capacity = max(capacity, 1)
    self.base = .allocate(capacity: self.capacity)
  }

  @inlinable
  func deallocate() {
    self.base.deallocate()
  }

  @inlinable
  subscript(_ index: Int) -> Element {
    get {
      assert(index >= 0 && index < self.count, "Column index \(index) out of 0..<\(self.count)")
      return self.base[index]
    }
    nonmutating set {
      assert(index >= 0 && index < self.count, "Column index \(index) out of 0..<\(self.count)")
      self.base[index] = newValue
    }
  }

  @inlinable
  subscript(_ index: Int32) -> Element {
    get { self[Int(index)] }
    nonmutating set { self[Int(index)] = newValue }
  }

  /// Appends `value`, returning its index.
  @inlinable @discardableResult
  mutating func append(_ value: Element) -> Int32 {
    if self.count == self.capacity { self.grow(to: self.capacity * 2) }
    self.base[self.count] = value
    self.count += 1
    return Int32(self.count - 1)
  }

  /// Makes room for `count` more without growing again.
  @inlinable
  mutating func reserve(_ extra: Int) {
    if self.count + extra > self.capacity { self.grow(to: max(self.capacity * 2, self.count + extra)) }
  }

  /// Appends `n` rows without initialising them, growing at most once: the pointer to the first
  /// new row, for the caller to fill (a `memcpy` of a range of another column).
  @inlinable @discardableResult
  mutating func appendUninitialized(_ n: Int) -> UnsafeMutablePointer<Element> {
    self.reserve(n)
    let first = self.base + self.count
    self.count += n
    return first
  }

  /// Appends `n` copies of `value`.
  @inlinable
  mutating func append(repeating value: Element, count n: Int) {
    self.reserve(n)
    (self.base + self.count).initialize(repeating: value, count: n)
    self.count += n
  }

  @usableFromInline
  mutating func grow(to newCapacity: Int) {
    let fresh = UnsafeMutablePointer<Element>.allocate(capacity: newCapacity)
    fresh.moveInitialize(from: self.base, count: self.count)
    self.base.deallocate()
    self.base = fresh
    self.capacity = newCapacity
    ColumnStats.growths &+= 1
  }

  @inlinable
  mutating func removeAll() {
    self.count = 0
  }

  /// Removes the element at `index`, shifting the rest down: for short columns.
  @inlinable
  mutating func remove(at index: Int) {
    var i = index
    while i + 1 < self.count {
      self.base[i] = self.base[i + 1]
      i += 1
    }
    self.count -= 1
  }

  @inlinable
  var isEmpty: Bool { self.count == 0 }

  @inlinable
  var buffer: UnsafeMutableBufferPointer<Element> {
    UnsafeMutableBufferPointer(start: self.base, count: self.count)
  }
}

/// How many times any column grew: a steady frame grows none. For tests and the debug overlay.
public enum ColumnStats {
  nonisolated(unsafe) public static var growths = 0
}
