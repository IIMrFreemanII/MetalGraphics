import BenchKit
import MetalGraphicsLib
import ReactiveUI

/// A square of s3: its offset and its fill animate together, forever.
@Component
final class BenchSquare : SingleChildElement {
  let index: Int
  let period: Float
  let from: float4
  let to: float4
  @State var moved: Bool = false

  init(index: Int, count: Int) {
    self.index = index
    self.period = Float(BenchSpec.shapePeriod(index))
    let hue = Double(index) / Double(max(count, 1))
    self.from = .bench(BenchData.color(hue: hue))
    self.to = .bench(BenchData.color(hue: hue + 0.5))
    super.init()
  }

  @UIElementBuilder var body: [UIElement] {
    Rectangle(self.moved ? self.to : self.from)
      .frame(width: 16, height: 16)
      .cornerRadius(4)
      .offset(x: 0, y: self.moved ? 8 : 0)
      .animation(.easeInOut(self.period).repeatForever(), value: self.moved)
  }

  // A square in a list is mounted more than once as the list attaches it; a toggle on each
  // would turn the animation back off. Started once.
  override func onMount(_ context: UIContext) {
    if !self.moved { self.moved = true }
  }
}

/// A line of up to 40 squares.
@Component
final class BenchSquareLine : SingleChildElement {
  @State var cells: [BenchIndex]
  let count: Int

  init(line: Int, count: Int) {
    let first = line * 40
    self.cells = (first..<min(first + 40, count)).map { BenchIndex(id: $0) }
    self.count = count
    super.init()
  }

  @UIElementBuilder var body: [UIElement] {
    HList(spacing: 6, items: self.cells) { cell in
      BenchSquare(index: cell.id, count: self.count)
    }
  }
}

/// s3: `n` squares, 40 to a line.
@Component
final class AnimationsScenario : SingleChildElement {
  @State var lines: [BenchIndex] = (0..<((Bench.options.n + 39) / 40)).map { BenchIndex(id: $0) }

  @UIElementBuilder var body: [UIElement] {
    VList(alignment: .leading, spacing: 6, items: self.lines) { line in
      BenchSquareLine(line: line.id, count: Bench.options.n)
    }
    .frame(maxWidth: .infinity, maxHeight: .infinity, alignment: .topLeading)
    .padding(16)
  }
}
