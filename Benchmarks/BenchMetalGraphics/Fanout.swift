import BenchKit
import MetalGraphicsLib
import ReactiveUI

/// s6's shared model: one value every cell reads.
@Model
final class BenchModel {
  static let shared = BenchModel()

  var value: Int = 0
}

/// A cell of s6: a component of its own, reading the model itself.
@Component
final class FanoutCell : SingleChildElement {
  @Bindable let model: BenchModel = .shared
  let index: Int

  init(index: Int) {
    self.index = index
    super.init()
  }

  @UIElementBuilder var body: [UIElement] {
    Text("\(self.index): \(self.model.value)")
      .font(Bench.font)
      .foregroundColor(.label)
      .frame(width: 80, height: 22)
  }
}

/// A line of up to 10 cells.
@Component
final class FanoutLine : SingleChildElement {
  @State var cells: [BenchIndex]

  init(line: Int, count: Int) {
    let first = line * 10
    self.cells = (first..<min(first + 10, count)).map { BenchIndex(id: $0) }
    super.init()
  }

  @UIElementBuilder var body: [UIElement] {
    HList(spacing: 4, items: self.cells) { cell in
      FanoutCell(index: cell.id)
    }
  }
}

/// s6: `n` cells, 10 to a line, all reading one model the driver writes every tick.
@Component
final class FanoutScenario : SingleChildElement {
  @State var lines: [BenchIndex] = (0..<((Bench.options.n + 9) / 10)).map { BenchIndex(id: $0) }

  @UIElementBuilder var body: [UIElement] {
    VList(alignment: .leading, spacing: 4, items: self.lines) { line in
      FanoutLine(line: line.id, count: Bench.options.n)
    }
    .frame(maxWidth: .infinity, maxHeight: .infinity, alignment: .topLeading)
    .padding(16)
  }
}
