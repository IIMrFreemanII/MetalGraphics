import MetalGraphicsCore
import simd

/// Long lists and grids: what records only the rows in view.
extension ImmediateContext {
  /// A scrolling list of `count` rows of `rowHeight` points, `spacing` apart, inside `padding`,
  /// that calls `row` only for the rows in view (and `overscan` either side): a list of 100 000
  /// records about forty. Rows are laid out leading, as wide as the list. The offset is kept by
  /// `id`, like `scroll`'s. `LazyVStack` in a `ScrollView`, immediate.
  ///
  ///     ui.list("rows", count: rows.count, rowHeight: 22) { i in
  ///       ui.text(rows[i].title)
  ///     }
  @inlinable
  public func list(
    _ id: ImText, count: Int, rowHeight: Float, spacing: Float = 0, padding: Float = 0, overscan: Int = 2,
    _ style: Style = .none, row: (Int) -> Void
  ) {
    let key = self.id(id)
    let slot = self.scrolls.slot(for: key, frame: self.frame)
    self.applyScroll(slot, axis: .vertical)
    let state = self.scrolls.values[slot]
    let pitch = rowHeight + spacing
    // Last frame's viewport; before the first layout, the window's height.
    let viewport = state.viewport.y > 0 ? state.viewport.y : self.size.y
    let top = max(0, state.offset.y - padding)
    let first = max(0, min(count, Int(top / pitch) - overscan))
    let last = max(first, min(count, Int(((top + viewport) / pitch).rounded(.up)) + overscan))

    var s = style
    if s.spec.x.mode == .fit, s.spec.x.max == .infinity { s.spec.x.mode = .grow }
    if s.spec.y.mode == .fit, s.spec.y.max == .infinity { s.spec.y.mode = .grow }
    self.open(.scroll, s, id: key, align: float2(0, 0), flags: .clips, payload: slot)
    var content = Style().padding(padding)
    content.spec.x.mode = .grow
    content.spec.x.max = .infinity
    self.open(.vstack, content, spacing: 0, align: float2(0, 0))
    // What is above and below the rows in view, as two boxes of their height.
    let before = Float(first) * pitch
    let after = Float(count - last) * pitch - (count > last ? 0 : 0)
    if before > 0 { self.append(.spacer, Style().frame(height: before)) }
    var rowStyle = Style().frame(height: rowHeight)
    rowStyle.spec.x.mode = .grow
    rowStyle.spec.x.max = .infinity
    let lastIndex = count - 1
    for i in first..<last {
      self.idStack.append(self.id(UInt64(bitPattern: Int64(i))))
      // A row and the gap after it: one box `pitch` high but for the last row.
      var r = rowStyle
      if spacing > 0, i < lastIndex { r.spec.padding.z = spacing; r.spec.y.value = pitch }
      self.open(.zstack, r, align: float2(0, 0.5))
      row(i)
      self.close()
      self.idStack.count -= 1
    }
    if after > 0 { self.append(.spacer, Style().frame(height: max(0, after - (count > 0 ? spacing : 0)))) }
    self.close()
    self.close()
  }

  /// `count` cells, `columns` to a row, `spacing` apart both ways, calling `cell` for each:
  /// a fixed-column grid (`Grid` with equal columns, or `LazyVGrid` without the laziness).
  @inlinable
  public func grid(count: Int, columns: Int, spacing: Float = 0, _ style: Style = .none, cell: (Int) -> Void) {
    let columns = max(columns, 1)
    self.open(.vstack, style.alignment(.topLeading), spacing: spacing, align: float2(0, 0))
    var i = 0
    while i < count {
      var line = Style()
      line.spacing = spacing
      self.open(.hstack, line, align: float2(0, 0))
      let end = min(i + columns, count)
      while i < end {
        self.idStack.append(self.id(UInt64(bitPattern: Int64(i))))
        cell(i)
        self.idStack.count -= 1
        i += 1
      }
      self.close()
    }
    self.close()
  }
}
