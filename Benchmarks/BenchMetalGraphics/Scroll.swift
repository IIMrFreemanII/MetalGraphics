import BenchKit
import MetalGraphicsLib
import ReactiveUI

/// s4: a lazy list of `n` rows in a scroll view, which the driver sets to a new offset every
/// tick. Built by hand, not with `@Component`: the driver needs the scroll view itself.
final class ScrollScenario {
  let scroll: ScrollView
  private let contentHeight: Double

  init(rows: [BenchRow]) {
    self.contentHeight = Double(rows.count) * BenchSpec.rowHeight + 2 * BenchSpec.padding
    self.scroll = ScrollView {
      LazyVStack(alignment: .leading, items: rows) { row in
        BenchRowView(row: row)
      }
      .frame(maxWidth: .infinity, alignment: .leading)
      .padding(16)
    }
  }

  func step(_ context: UIContext, tick: Int) {
    let offset = BenchSpec.scrollOffset(
      tick: tick, contentHeight: self.contentHeight, viewportHeight: Double(self.scroll.size.y)
    )
    self.scroll.scrollTo(offset: float2(0, Float(offset)), context, animation: nil)
  }
}
