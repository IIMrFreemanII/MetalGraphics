import MetalGraphicsCore
import simd

/// The column a table sorts by and which way. The app sorts its own data from it: the table
/// never reorders rows. `KeyPathComparator`'s immediate counterpart.
public struct TableSort: Equatable, Sendable {
  public var column: Int
  public var ascending: Bool

  public init(column: Int, ascending: Bool) {
    self.column = column
    self.ascending = ascending
  }
}

/// Sizes of the list-like widgets (table, outline, sidebar), each mirroring a retained constant.
public enum ListMetrics {
  /// A row's height: `ListRow`'s default `height` (24).
  public static let rowHeight: Float = 24
  /// Between a table cell's edges and its content: `TableMetrics.cellPadding` (6, 3).
  static let cellPadding = float2(6, 3)
  /// A column never narrows below this when its header divider is dragged.
  static let minColumnWidth: Float = 24
  /// How wide a header divider's grab area is: `TableMetrics.handleWidth` is 12 and centred on
  /// the edge; here it sits just inside the column's trailing edge.
  static let handleWidth: Float = 6
  /// From a row highlight's edge to its content: `ListRowFace.padding`.
  static let rowPadding: Float = 8
  /// One level of an outline's indentation: `ListRow(indent: depth * 14)` as the demos use it.
  static let indent: Float = 14
  /// The width of an outline's disclosure indicator.
  static let indicatorWidth: Float = 14
  /// A sidebar link's height: `NavigationMetrics.sidebarRowHeight`.
  static let sidebarRowHeight: Float = 26
  /// A sidebar's width: `NavigationMetrics.sidebarWidth`.
  static let sidebarWidth: Float = 232
  /// Between a sidebar's edge and its links: `NavigationMetrics.sidebarInset`.
  static let sidebarInset: Float = 10
  /// Above and below a sidebar's content: `NavigationMetrics.sidebarVerticalInset`.
  static let sidebarVerticalInset: Float = 8
  /// A navigation bar's height: `NavigationMetrics.barHeight`.
  static let barHeight: Float = 38
  /// Between a bar's edge and its items.
  static let barInset: Float = 10
}

extension ImmediateContext {
  // MARK: Table

  /// A table of `rows` rows and `columns` columns under a header row: click a header to sort by
  /// that column, again to reverse (an arrow shows the sort); click a row to select it; Up and
  /// Down move the selection while the table has focus; drag the divider at a column's trailing
  /// edge to resize it. Only the rows in view are recorded (a table of 100 000 records a few
  /// dozen nodes), and the table never reorders them: the app sorts its data from `sort`.
  /// Widths are kept by table id and column, starting at `width(column)`; the last column also
  /// takes any room left. True on the frame the selection or the sort changed. `Table`'s
  /// immediate counterpart.
  ///
  ///     let changed = ui.table("people", rows: people.count, columns: 2, selection: &selected, sort: &sort,
  ///                            header: { $0 == 0 ? "Name" : "Age" }, width: { $0 == 0 ? 160 : 60 }) { row, column in
  ///       ui.text(column == 0 ? people[row].name : "\(people[row].age)", lineLimit: 1)
  ///     }
  ///     if changed { sortPeople(by: sort) }
  ///
  /// A row's automation label is "Row N"; wrap its first cell in `.help("…")` for a label of
  /// your own. Header cells are found by their titles. `headerColor` gives a title a colour of its own, and `shaded` washes rows,
  /// every other one say, so that the eye keeps to a line.
  @discardableResult
  public func table(
    _ id: ImText, rows: Int, columns: Int, selection: inout Int?, sort: inout TableSort?,
    rowHeight: Float = ListMetrics.rowHeight, _ style: Style = .none,
    header: (Int) -> ImText, width: (Int) -> Float, headerColor: (Int) -> float4 = { _ in .secondaryLabel },
    shaded: (_ row: Int) -> Bool = { _ in false }, cell: (_ row: Int, _ column: Int) -> Void
  ) -> Bool {
    let key = self.id(id)
    let theme = self.theme
    var changed = false
    let outerMeta = self.nodes.metas.append(NodeMeta(label: id, role: .list))
    self.open(.vstack, Self.flexible(style), id: IDHash.hash(0x7AB1, seed: key), align: float2(0, 0), meta: outerMeta)

    // Header: titles over the columns, each a sort button, and a divider handle after all but the last.
    let scope = IDHash.hash(0x7AB2, seed: key)
    self.idStack.append(scope)
    var headStyle = Style().background(.barOverContent)
    headStyle.spec.x.mode = .grow
    headStyle.spec.x.max = .infinity
    self.open(.hstack, headStyle, align: float2(0, 0.5))
    for c in 0..<columns {
      let w = self.columnWidth(scope, c, initial: width(c))
      let last = c == columns - 1
      let title = header(c)
      let titleID = self.id(UInt64(c))
      let tap = self.interact(titleID)
      if tap.clicked {
        if let current = sort, current.column == c {
          sort = TableSort(column: c, ascending: !current.ascending)
        } else {
          sort = TableSort(column: c, ascending: true)
        }
        changed = true
        self.wantsFrame = true
      }
      var cellStyle = Style().padding(horizontal: ListMetrics.cellPadding.x, vertical: ListMetrics.cellPadding.y).clipped()
      if last {
        cellStyle.spec.x.min = w
        cellStyle.spec.x.mode = .grow
      } else {
        cellStyle.spec.x.mode = .fixed
        cellStyle.spec.x.value = w - ListMetrics.handleWidth
      }
      // Its value for automation: 1 while the table sorts by this column ascending, -1 descending.
      var sortValue = Float.nan
      if let current = sort, current.column == c { sortValue = current.ascending ? 1 : -1 }
      let meta = self.nodes.metas.append(NodeMeta(label: title, role: .button, value: sortValue))
      self.open(.hstack, cellStyle.spacing(theme.spacing.xxs), id: titleID, align: float2(0, 0.5), flags: .interactive, interact: tap.slot, meta: meta)
      self.appendText(title, role: .callout, color: headerColor(c), lineLimit: 1, style: Style())
      if let current = sort, current.column == c {
        self.animatedIcon(.sort, active: current.ascending, color: .secondaryLabel)
      }
      self.close()
      if !last { self.columnHandle(scope, c, width: w) }
    }
    self.close()
    self.idStack.count -= 1
    self.append(.divider, Style().frame(height: 1).frame(maxWidth: .infinity).background(.separator))

    // Keys, before the rows: Up and Down move the selection and keep it in view.
    let focusKey = IDHash.hash(0x7AB3, seed: key)
    let focused = self.focusable(focusKey)
    if focused, rows > 0 {
      var next = selection
      if self.takeKey(.downArrow) { next = min(rows - 1, (selection ?? -1) + 1) }
      if self.takeKey(.upArrow) { next = max(0, (selection ?? rows) - 1) }
      if next != selection {
        selection = next
        changed = true
        self.reveal(key, row: next!, pitch: rowHeight)
      }
    }

    self.list(id, count: rows, rowHeight: rowHeight) { row in
      let rowID = self.id(0x7AB4)
      let state = self.interact(rowID)
      if state.pressed || state.clicked { _ = self.focusable(focusKey, take: true) }
      if state.clicked, selection != row {
        selection = row
        changed = true
        self.wantsFrame = true
      }
      let selected = selection == row
      var rowStyle = Style().clipped()
      rowStyle.spec.x.mode = .grow
      rowStyle.spec.x.max = .infinity
      rowStyle.spec.y.mode = .grow
      rowStyle.spec.y.max = .infinity
      if selected {
        rowStyle = rowStyle.background(.selection)
        rowStyle.flags.insert(.selected)
      } else if shaded(row) {
        rowStyle = rowStyle.background(.hover.withAlpha(0.5))
      }
      let meta = self.nodes.metas.append(NodeMeta(label: "Row \(row)", role: .row))
      self.open(.hstack, rowStyle, id: rowID, align: float2(0, 0.5), flags: .interactive, interact: state.slot, meta: meta)
      self.idStack.append(rowID)
      for c in 0..<columns {
        let w = self.columnWidth(scope, c, initial: width(c))
        var cellStyle = Style().padding(horizontal: ListMetrics.cellPadding.x, vertical: ListMetrics.cellPadding.y).clipped()
        if c == columns - 1 {
          cellStyle.spec.x.min = w
          cellStyle.spec.x.mode = .grow
        } else {
          cellStyle.spec.x.mode = .fixed
          cellStyle.spec.x.value = w
        }
        self.idStack.append(self.id(UInt64(c)))
        self.open(.zstack, cellStyle, align: float2(0, 0.5))
        cell(row, c)
        self.close()
        self.idStack.count -= 1
      }
      self.idStack.count -= 1
      self.close()
    }
    self.close()
    return changed
  }

  /// The width of column `column` of the table whose header scope is `scope`: what a drag left,
  /// or `initial` before one. Kept in a scroll slot: `offset.x` the width (0 for none),
  /// `offset.y` the width when the drag began, `origin.x` the pointer's x then.
  func columnWidth(_ scope: UInt64, _ column: Int, initial: Float) -> Float {
    let slot = self.scrolls.slot(for: IDHash.hash(0x1000 &+ UInt64(column), seed: scope), frame: self.frame)
    let w = self.scrolls.values[slot].offset.x
    return w > 0 ? w : initial
  }

  /// The draggable divider at the trailing edge of a header cell, `width` the column's width now:
  /// a hairline in a grab area.
  private func columnHandle(_ scope: UInt64, _ column: Int, width: Float) {
    let key = IDHash.hash(0x1000 &+ UInt64(column), seed: scope)
    let slot = self.scrolls.slot(for: key, frame: self.frame)
    let handleID = IDHash.hash(0x2000 &+ UInt64(column), seed: scope)
    let state = self.interact(handleID)
    if state.hovered || state.pressed { self.pointerStyle = .columnResize }
    if state.pressed {
      var s = self.scrolls.values[slot]
      if self.input.leftMouseDown {
        s.offset = float2(width, width)
        s.origin.x = self.pointer.x
      } else {
        s.offset.x = max(ListMetrics.minColumnWidth, s.offset.y + self.pointer.x - s.origin.x)
      }
      self.scrolls.values[slot] = s
      self.wantsFrame = true
    }
    let meta = self.nodes.metas.append(NodeMeta(label: "Resize column \(column)", role: .other))
    var handle = Style().frame(width: ListMetrics.handleWidth).frame(maxHeight: .infinity)
    handle.spec.align = float2(1, 0.5)
    self.open(.zstack, handle, id: handleID, align: float2(1, 0.5), flags: .interactive, interact: state.slot, meta: meta)
    self.append(.shape, Style().frame(width: 1, height: 14).background(.separator))
    self.close()
  }

  /// Scrolls the list with scroll key `key` so `row` shows, as last frame measured it.
  func reveal(_ key: UInt64, row: Int, pitch: Float) {
    let slot = self.scrolls.existing(key)
    guard slot >= 0 else { return }
    var s = self.scrolls.values[slot]
    let top = Float(row) * pitch
    if top < s.offset.y {
      s.offset.y = top
    } else if s.viewport.y > 0, top + pitch > s.offset.y + s.viewport.y {
      s.offset.y = top + pitch - s.viewport.y
    }
    self.scrolls.values[slot] = s
  }
}
