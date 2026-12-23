import simd

/// Rows of `items` in a line, built only while they are near what a scroll view shows. What
/// `LazyVStack` and `LazyHStack` share.
///
/// Each row is made by `onCreate` the first time it comes into view, mounted while it is within
/// the visible part of the enclosing scroll views plus some overscan, and unmounted, but kept
/// with its state, once it is well out of it. Rows never built take the average length of the
/// rows measured so far, so the stack's length is an estimate until every row has been seen;
/// when a row built as the stack is positioned turns out longer or shorter than that, the stack
/// and its containers are laid out again before the frame is drawn (`UIContext.update` runs
/// another pass). Outside a scroll view every row is built.
///
/// Along its axis a lazy stack is as long as its rows and spacing; across it, it takes what it
/// is offered, or its widest row when asked for its ideal size. Rows are offered the stack's
/// breadth and their ideal length.
///
/// `ScrollViewProxy.scrollTo` also reaches rows not built yet, by their item's id: at the place the
/// average row length gives them, exact when all rows are of one length.
public class LazyStack<T: Identifiable> : MultiChildElement, TreeRowSplicing {
  /// 0 for a horizontal stack, 1 for a vertical one.
  let axis: Int
  public var spacing: Float
  public private(set) var items: [T]
  private let create: (T) -> UIElement

  /// Where rows narrower than the stack sit across it, from 0 (top or leading) to 1.
  var crossAlignment: Float { 0.5 }

  /// How many rows scrolled out of view are kept, unmounted, before the oldest are dropped.
  public var retainedRowLimit = 256

  // Rows built so far, which item each is, and the length each was last measured at.
  var elements: [T.ID: UIElement] = [:]
  private var ids: [ObjectIdentifier: T.ID] = [:]
  private var lengths: [T.ID: Float] = [:]
  private var measuredTotal: Float = 0
  /// The same lengths by index into `items`, NaN for a row never measured, and their prefix
  /// sums: what layout reads, so a pass neither hashes ids nor walks every item. `lengthAt`
  /// follows every insert, remove and move (a memmove), so the sums are rebuilt from it in one
  /// pass, without a lookup per row, when items change (`indexDirty`).
  private(set) var lengthAt: [Float] = []
  private var measuredSums = PrefixSums()
  private var measuredCounts = PrefixSums()
  private var indexDirty = true
  // Rows no longer shown, oldest first, from `retiredHead` on.
  private var retired: [T.ID] = []
  private var retiredHead = 0

  /// The rows built and mounted: `children`, in item order.
  var built: Range<Int> = 0..<0
  /// The part of the stack a scroll view last showed, along its axis, from its start.
  private var visible: ClosedRange<Float>? = nil
  private var crossProposal: Float? = nil
  private var crossLength: Float = 0
  private var mainLength: Float = 0
  /// Where it was last positioned.
  private var origin: float2 = .zero
  private weak var context: UIContext? = nil
  // Scratch for `build`, reused so building allocates nothing once warmed up.
  private var nextChildren: [UIElement] = []
  private var kept: Set<ObjectIdentifier> = []
  /// Where its rows sit in the context's tree order: what lets the rows it mounts and unmounts
  /// be spliced in rather than the whole order rebuilt (H6.4).
  var treeRecord = TreeRowRecord()

  /// How far before and after the visible part rows are built.
  private static var overscan: Float { 200 }
  /// How much is built before any scroll view has said what it shows.
  private static var initialExtent: Float { 1000 }
  private static var defaultLength: Float { 40 }

  init(axis: Int, spacing: Float, items: [T], onCreate: @escaping (T) -> UIElement) {
    self.axis = axis
    self.spacing = spacing
    self.items = items
    self.lengthAt = Array(repeating: .nan, count: items.count)
    self.create = onCreate
    super.init()
    // Reads the scroll viewport as it is positioned, which moves without anything being sized.
    self.positionsEveryPass = true
  }

  public override func mount(_ context: UIContext) {
    self.context = context
  }

  public override func getSize() -> float2 {
    var size = float2()
    size[self.axis] = self.mainLength
    size[1 - self.axis] = self.crossLength
    return size
  }

  // MARK: - Items

  public func setItems(_ items: [T], _ context: UIContext, animation: UIAnimation? = nil) -> Void {
    self.items = items
    self.indexDirty = true
    let ids = Set(items.map(\.id))
    for id in self.elements.keys where !ids.contains(id) {
      self.forget(id)
    }
    // A full replace: the one place the lengths are looked up by id for every row.
    self.lengthAt.removeAll(keepingCapacity: true)
    self.lengthAt.reserveCapacity(items.count)
    for item in items { self.lengthAt.append(self.lengths[item.id] ?? .nan) }
    // Rows kept keep their layout: only this stack's is out of date.
    context.invalidateLayout(of: self, animation: animation)
    context.invalidate(.treeOrder)
  }

  public func insertRow(_ item: T, at index: Int, _ context: UIContext, animation: UIAnimation? = nil) -> Void {
    let index = min(max(index, 0), self.items.count)
    self.items.insert(item, at: index)
    self.lengthAt.insert(self.lengths[item.id] ?? .nan, at: index)
    self.indexDirty = true
    // This stack's own layout: the rows already built keep theirs. The tree order changes only
    // if the rows built do, which `build` tells the context in that layout.
    context.invalidateLayout(of: self, animation: animation)
  }

  public func removeRow(_ item: T, at index: Int, _ context: UIContext, animation: UIAnimation? = nil) -> Void {
    guard self.items.indices.contains(index) else { return }
    self.items.remove(at: index)
    self.lengthAt.remove(at: index)
    self.indexDirty = true
    // A built row is unmounted now: its rows' part of the tree order is spliced, and the rows
    // that come into view in its place are, by `build`, in the next layout.
    let opened = context.beginRowChanges(self)
    self.forget(item.id)
    context.endRowChanges(self, opened: opened)
    context.invalidateLayout(of: self, animation: animation)
  }

  /// Moves the rows at `source` to before the row that was at `destination`, as
  /// `Array.moveElements(fromOffsets:toOffset:)` does `items`. Rows keep their elements, state
  /// and measured lengths; nothing is rebuilt but the index, and only the rows whose order
  /// changed need the tree order again.
  public func moveRows(fromOffsets source: IndexSet, toOffset destination: Int, _ context: UIContext, animation: UIAnimation? = nil) -> Void {
    let moving = source.filter { $0 < self.items.count }
    guard let first = moving.first, let last = moving.last else { return }
    self.items.moveElements(fromOffsets: source, toOffset: destination)
    self.lengthAt.moveElements(fromOffsets: source, toOffset: destination)
    self.indexDirty = true
    context.invalidateLayout(of: self, animation: animation)
    // The built rows are in item order: they change only if the move touches them.
    let low = min(first, max(destination, 0))
    let high = max(last, min(destination, self.items.count) - 1)
    if low < self.built.upperBound && high >= self.built.lowerBound {
      context.invalidate(.treeOrder)
    }
  }

  /// Moves the row at `from` to index `to`, as an array's `remove(at:)` then `insert(_:at:)`.
  public func moveRow(from: Int, to: Int, _ context: UIContext, animation: UIAnimation? = nil) -> Void {
    self.moveRows(fromOffsets: IndexSet(integer: from), toOffset: to > from ? to + 1 : to, context, animation: animation)
  }

  private func forget(_ id: T.ID) {
    if let element = self.elements.removeValue(forKey: id) {
      self.ids.removeValue(forKey: ObjectIdentifier(element))
      if element.mounted, let context = self.context {
        element.handleUnmount(context)
      }
    }
    if let length = self.lengths.removeValue(forKey: id) {
      self.measuredTotal -= length
    }
  }

  // MARK: - Lengths

  private var estimatedLength: Float {
    self.lengths.isEmpty ? Self.defaultLength : self.measuredTotal / Float(self.lengths.count)
  }

  private func record(_ id: T.ID, at index: Int, _ length: Float) {
    let old = self.lengths[id]
    self.measuredTotal += length - (old ?? 0)
    self.lengths[id] = length
    let previous = self.lengthAt[index]
    self.lengthAt[index] = length
    guard !self.indexDirty else { return }
    if previous.isNaN {
      self.measuredSums.add(Double(length), at: index)
      self.measuredCounts.add(1, at: index)
    } else {
      self.measuredSums.add(Double(length) - Double(previous), at: index)
    }
  }

  /// Brings the prefix sums up to date with `lengthAt`, after an insert, remove, move or new
  /// items. One pass over the floats, O(rows), and only then.
  func rebuildIndex() {
    guard self.indexDirty else { return }
    self.indexDirty = false
    let count = self.items.count
    assert(self.lengthAt.count == count, "lengthAt is out of step with items")
    self.lengthAt.withUnsafeBufferPointer { lengths in
      self.measuredSums.reset(count: count) { lengths[$0].isNaN ? 0 : Double(lengths[$0]) }
      self.measuredCounts.reset(count: count) { lengths[$0].isNaN ? 0 : 1 }
    }
  }

  /// Where row `index` starts along the axis (`items.count` for the end, spacing included):
  /// unmeasured rows at the estimate. O(log rows).
  func start(_ index: Int) -> Float {
    let estimate = Double(self.estimatedLength)
    let measured = self.measuredSums.sum(before: index)
    let counted = self.measuredCounts.sum(before: index)
    return Float(Double(index) * (estimate + Double(self.spacing)) + measured - counted * estimate)
  }

  /// The stack's length along its axis: every row and the spacing between them.
  private var totalLength: Float {
    self.items.isEmpty ? 0 : self.start(self.items.count) - self.spacing
  }

  /// The first row that ends after `offset`. O(log² rows).
  func row(at offset: Float) -> Int {
    var low = 0
    var high = self.items.count
    while low < high {
      let middle = (low + high) / 2
      if self.start(middle + 1) <= offset { low = middle + 1 } else { high = middle }
    }
    return low
  }

  /// The rows to build: those within the visible part plus overscan, all of them outside a
  /// scroll view, or the first ones before a scroll view has said anything.
  private func wantedRows() -> Range<Int> {
    self.rebuildIndex()
    let count = self.items.count
    guard count > 0 else { return 0..<0 }
    let range: ClosedRange<Float>
    if let visible = self.visible {
      range = (visible.lowerBound - Self.overscan)...(visible.upperBound + Self.overscan)
    } else if LazyStackViewport.inScrollView {
      range = 0...Self.initialExtent
    } else {
      return 0..<count
    }
    let first = self.row(at: max(range.lowerBound, 0))
    let last = self.row(at: range.upperBound)
    return first ..< min(max(last + 1, first + 1), count)
  }

  // MARK: - Building rows

  /// Builds and mounts the rows in `range`, and unmounts those outside it. Returns whether a
  /// row was added, which then needs sizing. O(rows built); allocates only for rows new to it.
  @discardableResult
  private func build(_ range: Range<Int>) -> Bool {
    self.nextChildren.removeAll(keepingCapacity: true)
    var same = self.children.count == range.count
    for index in range {
      let item = self.items[index]
      let element: UIElement
      if let existing = self.elements[item.id] {
        element = existing
      } else {
        element = self.create(item)
        self.elements[item.id] = element
        self.ids[ObjectIdentifier(element)] = item.id
      }
      same = same && self.children[self.nextChildren.count] === element
      self.nextChildren.append(element)
    }
    self.built = range
    guard !same else { return false }

    let context = self.mounted ? self.context : nil
    // The rows' registrations are this stack's: the context splices its range of the tree order
    // instead of rebuilding it whole (H6.4).
    let opened = context?.beginRowChanges(self) ?? false
    self.kept.removeAll(keepingCapacity: true)
    for element in self.nextChildren {
      self.kept.insert(ObjectIdentifier(element))
    }
    for child in self.children where !self.kept.contains(ObjectIdentifier(child)) {
      if let context { child.handleUnmount(context) }
      if let id = self.ids[ObjectIdentifier(child)] {
        self.retired.append(id)
      }
    }
    // What was shown, to tell which rows are new.
    self.kept.removeAll(keepingCapacity: true)
    for child in self.children {
      self.kept.insert(ObjectIdentifier(child))
    }
    swap(&self.children, &self.nextChildren)
    self.nextChildren.removeAll(keepingCapacity: true)

    var added = false
    for child in self.children where !self.kept.contains(ObjectIdentifier(child)) {
      added = true
      if let context { child.handleMount(context, in: self) }
    }
    self.dropRetired()
    if let context {
      context.endRowChanges(self, opened: opened)
      // The rows built changed even if none registered anything.
      context.rowsChanged(self)
    }
    return added
  }

  /// Drops the oldest rows no longer shown, beyond `retainedRowLimit`.
  private func dropRetired() {
    while self.retired.count - self.retiredHead > self.retainedRowLimit {
      let id = self.retired[self.retiredHead]
      self.retiredHead += 1
      if let element = self.elements[id], !element.mounted {
        self.elements.removeValue(forKey: id)
        self.ids.removeValue(forKey: ObjectIdentifier(element))
      }
    }
    if self.retiredHead > 1024 {
      self.retired.removeFirst(self.retiredHead)
      self.retiredHead = 0
    }
  }

  /// Sizes the built rows for good and records their lengths. Returns whether any length changed.
  @discardableResult
  private func sizeBuiltRows() -> Bool {
    self.rebuildIndex()
    var changed = false
    var cross: Float = 0
    let proposal = ProposedSize.unspecified.with(1 - self.axis, self.crossProposal)
    // What a row not measured before was laid out at.
    let estimate = self.estimatedLength
    for (offset, child) in self.children.enumerated() {
      let size = child.layoutSize(proposal)
      let index = self.built.lowerBound + offset
      let id = self.items[index].id
      let length = size[self.axis]
      let known = self.lengthAt[index]
      if abs((known.isNaN ? estimate : known) - length) > 0.01 {
        changed = true
      }
      if known != length {
        self.record(id, at: index, length)
      }
      cross = max(cross, size[1 - self.axis])
    }
    self.crossLength = self.crossProposal ?? cross
    return changed
  }

  // MARK: - Layout

  public override func sizeThatFits(_ proposal: ProposedSize) -> float2 {
    self.rebuildIndex()
    var size = float2()
    size[self.axis] = self.totalLength
    size[1 - self.axis] = proposal[1 - self.axis] ?? self.crossLength
    return size
  }

  public override func calcSize(_ proposal: ProposedSize) -> float2 {
    self.crossProposal = proposal[1 - self.axis]
    self.rebuildIndex()
    self.build(self.wantedRows())
    self.sizeBuiltRows()
    self.mainLength = self.totalLength
    return self.getSize()
  }

  public override func calcPosition(_ position: float2) {
    self.origin = position
    let axis = self.axis
    if let viewport = LazyStackViewport.current {
      let from = viewport.min[axis] - position[axis]
      self.visible = from...max(from, viewport.max[axis] - position[axis])
    } else {
      self.visible = nil
    }

    // Scrolled to rows that are not built: build them now, so this frame shows them.
    let wanted = self.wantedRows()
    if !wanted.isEmpty && (wanted.lowerBound < self.built.lowerBound || wanted.upperBound > self.built.upperBound
        || self.built.count > wanted.count + 64) {
      let added = self.build(wanted)
      if added && self.sizeBuiltRows(), let context = self.context {
        // Measured unlike their estimate: the stack's length is not what was laid out. Only
        // this stack and its containers are sized again: in another pass of this frame when
        // this one is a layout pass's, or in this frame's pass when it is a scroll's.
        if ThreadState.current.layoutSizingPhase {
          // Positioned while its containers are still being sized, which clear their marks
          // as they finish: the whole tree, then.
          context.invalidate(.layout)
        } else {
          context.invalidateLayout(of: self)
        }
      }
    }

    for (offset, child) in self.children.enumerated() {
      let index = self.built.lowerBound + offset
      let childSize = child.getSize()
      var origin = float2()
      origin[axis] = position[axis] + self.start(index)
      origin[1 - axis] = position[1 - axis] + (self.crossLength - childSize[1 - axis]) * self.crossAlignment
      self.place(child, at: origin, in: position)
    }
  }
}

/// Where a lazy stack's rows are along its axis, by index, measured or estimated: what a
/// `ChatTranscript` scrolls and anchors by. Each is O(log rows).
protocol LazyRowGeometry: AnyObject {
  var rowCount: Int { get }
  /// The rows built and mounted.
  var builtRange: Range<Int> { get }
  /// Where row `index` starts from the stack's start (`rowCount` for its end, spacing included).
  func rowStart(_ index: Int) -> Float
  /// The first row that ends after `offset` (`rowCount` past the end).
  func rowIndex(endingAfter offset: Float) -> Int
  /// Row `index`'s id, as text.
  func rowIDString(at index: Int) -> String
  /// Where the row of the item `id` is, in the window; nil without such an item. O(rows).
  func rowFrame(of id: AnyHashable) -> (position: float2, size: float2)?
}

extension LazyStack: LazyRowGeometry {
  var rowCount: Int { self.items.count }
  var builtRange: Range<Int> { self.built }

  func rowStart(_ index: Int) -> Float {
    self.rebuildIndex()
    return self.start(min(max(index, 0), self.items.count))
  }

  func rowIndex(endingAfter offset: Float) -> Int {
    self.rebuildIndex()
    return self.row(at: offset)
  }

  func rowIDString(at index: Int) -> String {
    self.items.indices.contains(index) ? String(describing: self.items[index].id) : ""
  }

  func rowFrame(of id: AnyHashable) -> (position: float2, size: float2)? {
    guard let id = id.base as? T.ID, let index = self.items.firstIndex(where: { $0.id == id }) else { return nil }
    let start = self.rowStart(index)
    var position = self.origin, size = self.getSize()
    position[self.axis] += start
    size[self.axis] = self.rowStart(index + 1) - start - (index + 1 < self.items.count ? self.spacing : 0)
    return (position, size)
  }

  /// The element of item `id`'s row, when it has been built.
  public func builtElement(for id: T.ID) -> UIElement? { self.elements[id] }
}

/// Rows of `items`, top to bottom, built only near what the enclosing scroll view shows. See
/// `LazyStack`.
public final class LazyVStack<T: Identifiable> : LazyStack<T> {
  public var alignment: HorizontalAlignment

  override var crossAlignment: Float { self.alignment.offset }

  public init(alignment: HorizontalAlignment = .center, spacing: Float = 0, items: [T], onCreate: @escaping (T) -> UIElement) {
    self.alignment = alignment
    super.init(axis: 1, spacing: spacing, items: items, onCreate: onCreate)
  }

  public func setAlignment(_ value: HorizontalAlignment, _ context: UIContext, animation: UIAnimation? = nil) -> Void {
    self.alignment = value
    context.invalidate(.layout, animation: animation)
  }
}

/// Rows of `items`, left to right, built only near what the enclosing scroll view shows. See
/// `LazyStack`.
public final class LazyHStack<T: Identifiable> : LazyStack<T> {
  public var alignment: VerticalAlignment

  override var crossAlignment: Float { self.alignment.offset }

  public init(alignment: VerticalAlignment = .center, spacing: Float = 0, items: [T], onCreate: @escaping (T) -> UIElement) {
    self.alignment = alignment
    super.init(axis: 0, spacing: spacing, items: items, onCreate: onCreate)
  }

  public func setAlignment(_ value: VerticalAlignment, _ context: UIContext, animation: UIAnimation? = nil) -> Void {
    self.alignment = value
    context.invalidate(.layout, animation: animation)
  }
}

extension LazyStack {
  public func setSpacing(_ value: Float, _ context: UIContext, animation: UIAnimation? = nil) -> Void {
    self.spacing = value
    context.invalidate(.layout, animation: animation)
  }
}

/// What the scroll views around the content being positioned show, in window coordinates: set
/// by each `ScrollView` around positioning its content, and read by lazy stacks.
enum LazyStackViewport {
  static var current: ClipRect? {
    get { ThreadState.current.lazyViewport }
    set { ThreadState.current.lazyViewport = newValue }
  }
  /// True while a scroll view's content is being sized, before it has a place.
  static var inScrollView: Bool {
    get { ThreadState.current.inScrollView }
    set { ThreadState.current.inScrollView = newValue }
  }
}

/// Prefix sums of a fixed number of values that change one at a time: a Fenwick (binary indexed)
/// tree. `add` and `sum(before:)` are O(log n); `reset` builds it in O(n).
struct PrefixSums {
  private var tree: [Double] = [0]

  /// Holds `count` values, `value(i)` each.
  mutating func reset(count: Int, _ value: (Int) -> Double) {
    self.tree.removeAll(keepingCapacity: true)
    self.tree.reserveCapacity(count + 1)
    self.tree.append(0)
    for index in 0..<count { self.tree.append(value(index)) }
    // Each node passes its sum to its parent: O(n).
    var index = 1
    while index <= count {
      let parent = index + (index & -index)
      if parent <= count { self.tree[parent] += self.tree[index] }
      index += 1
    }
  }

  /// Adds `delta` to the value at `index`.
  mutating func add(_ delta: Double, at index: Int) {
    var node = index + 1
    while node < self.tree.count {
      self.tree[node] += delta
      node += node & -node
    }
  }

  /// The sum of the values before `index`.
  func sum(before index: Int) -> Double {
    var node = min(index, self.tree.count - 1)
    var total: Double = 0
    while node > 0 {
      total += self.tree[node]
      node -= node & -node
    }
    return total
  }
}
