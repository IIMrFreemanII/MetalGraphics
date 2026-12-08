import BenchKit
import MetalGraphicsLib
import ReactiveUI

/// The row of s1, s4 and s5: a swatch, a title 120 wide, and a detail, 22 high.
@Component
final class BenchRowView : SingleChildElement {
  let row: BenchRow

  init(row: BenchRow) {
    self.row = row
    super.init()
  }

  @UIElementBuilder var body: [UIElement] {
    HStack(spacing: 8) {
      Rectangle(.bench(BenchData.color(hue: self.row.hue)))
        .frame(width: 12, height: 12)
        .cornerRadius(3)
      Text(self.row.title)
        .font(Bench.font)
        .foregroundColor(.label)
        .frame(width: 120, alignment: .leading)
      Text(self.row.detail)
        .font(Bench.font)
        .foregroundColor(.secondaryLabel)
    }
    .frame(height: 22)
  }
}

/// s1: an eager stack of `n` rows in a scroll view, never scrolled.
@Component
final class StaticScenario : SingleChildElement {
  @State var rows: [BenchRow] = BenchData.rows(Bench.options.n)

  @UIElementBuilder var body: [UIElement] {
    ScrollView {
      VList(alignment: .leading, items: self.rows) { row in
        BenchRowView(row: row)
      }
      .frame(maxWidth: .infinity, alignment: .leading)
      .padding(16)
    }
  }
}

/// s1 `lazy`: the same, in a lazy stack.
@Component
final class StaticLazyScenario : SingleChildElement {
  @State var rows: [BenchRow] = BenchData.rows(Bench.options.n)

  @UIElementBuilder var body: [UIElement] {
    ScrollView {
      LazyVStack(alignment: .leading, items: self.rows) { row in
        BenchRowView(row: row)
      }
      .frame(maxWidth: .infinity, alignment: .leading)
      .padding(16)
    }
  }
}

/// s5: a keyed lazy list the driver edits through the `@State` array's own mutation methods.
@Component
final class EditsScenario : SingleChildElement {
  @State var rows: [BenchRow] = BenchData.rows(Bench.options.n)
  private var script = EditScript(initialCount: Bench.options.n)

  @UIElementBuilder var body: [UIElement] {
    ScrollView {
      LazyVStack(alignment: .leading, items: self.rows) { row in
        BenchRowView(row: row)
      }
      .frame(maxWidth: .infinity, alignment: .leading)
      .padding(16)
    }
  }

  /// One tick's edit, applied incrementally.
  func step() {
    switch self.script.next(count: self.rows.count) {
    case .insert(let row, let index):
      self.insertRows(row, at: index)
    case .remove(let index):
      self.removeRows(at: index)
    case .move(let from, let to):
      guard from < self.rows.count, to < self.rows.count, from != to else { return }
      // `toOffset` counts in the array before the move, as SwiftUI's `move(fromOffsets:toOffset:)`.
      self.moveRows(fromOffsets: IndexSet(integer: from), toOffset: to > from ? to + 1 : to)
    }
  }
}
